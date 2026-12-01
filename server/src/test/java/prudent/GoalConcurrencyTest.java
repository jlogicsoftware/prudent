package prudent;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.fail;

import com.google.protobuf.Message;
import io.quarkus.narayana.jta.QuarkusTransaction;
import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.security.TestSecurity;
import io.restassured.response.Response;
import jakarta.inject.Inject;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.time.Instant;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import javax.sql.DataSource;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import prudent.goal.GoalAllocationEntity;
import prudent.goal.GoalEntity;
import prudent.privacy.PrudentDataEraser;
import prudent.proto.v1.CreateGoalAllocationRequest;
import prudent.proto.v1.GoalAllocationKind;

/**
 * Requests that lock several goals at once (jlogicsoftware/prudent#317). All of them must take the
 * goals in the database's id order, or two of them can each hold a goal the other waits for.
 *
 * <p>The two goals here differ in the <strong>high bit</strong> of their id, which is where the
 * database's order and {@link UUID#compareTo} disagree: Postgres compares the bytes as unsigned, so
 * {@link #LOW} comes first, while Java compares signed longs and puts {@link #HIGH} first.
 *
 * <p><strong>How the race is made repeatable.</strong> As in {@link AccountConcurrencyTest}, the
 * test holds a database lock (the "gate") on {@link #LOW}. The first request queues for it, then the
 * second starts and is waited for until it queues too. Releasing the gate hands {@link #LOW} to the
 * first: if the second is already holding {@link #HIGH}, the two deadlock and one answers 500.
 */
@QuarkusTest
class GoalConcurrencyTest {

  private static final String ALICE = PrudentTest.ALICE;
  private static final String ALLOCATIONS = "/api/v1/goal-allocations";

  private static final UUID LOW = UUID.fromString("11111111-1111-4111-8111-111111111111");
  private static final UUID HIGH = UUID.fromString("f1111111-1111-4111-8111-111111111111");

  @Inject DataSource dataSource;
  @Inject PrudentDataEraser eraser;

  private ExecutorService pool;

  @BeforeEach
  void seed() {
    PrudentTest.reset();
    PrudentTest.seedEligibleAccount(ALICE, "Savings", 1_000_00L, "PLN");
    // HIGH is inserted first, so a statement that takes the rows as it finds them, in no stated
    // order, meets it before LOW.
    seedGoal(HIGH, "Car");
    seedGoal(LOW, "Holiday");
    pool = Executors.newFixedThreadPool(2);
  }

  @AfterEach
  void stopThreads() throws InterruptedException {
    pool.shutdownNow();
    pool.awaitTermination(30, TimeUnit.SECONDS);
  }

  @ParameterizedTest(name = "allocating to the high id: {0}")
  @ValueSource(booleans = {false, true})
  @TestSecurity(user = PrudentTest.ALICE)
  void aMoveStartedDuringAnAllocation_waitsForItAndBothAreRecorded(boolean toHigh)
      throws Exception {
    assertStatus(201, pool.submit(() -> post(allocate(HIGH))));

    Future<Response> allocation;
    Future<Response> move;
    try (Gate gate = goalRow(LOW)) {
      allocation = pool.submit(() -> post(allocate(toHigh ? HIGH : LOW)));
      awaitWaiting(allocation, 1);
      move = pool.submit(() -> post(move(HIGH, LOW)));
      awaitWaiting(move, 2);
    }

    assertStatus(201, allocation);
    assertStatus(201, move);
    assertEquals(3, entries());
  }

  @Test
  @TestSecurity(user = PrudentTest.ALICE)
  void anErasureStartedDuringAMove_waitsForItAndLeavesNothing() throws Exception {
    assertStatus(201, pool.submit(() -> post(allocate(HIGH))));

    Future<Response> move;
    Future<?> erasure;
    try (Gate gate = goalRow(LOW)) {
      move = pool.submit(() -> post(move(HIGH, LOW)));
      awaitWaiting(move, 1);
      erasure =
          pool.submit(
              () ->
                  QuarkusTransaction.requiringNew()
                      .call(() -> eraser.erase(UUID.fromString(ALICE))));
      awaitWaiting(erasure, 2);
    }

    assertStatus(201, move);
    erasure.get(60, TimeUnit.SECONDS);
    assertEquals(0, entries());
    assertEquals(0, goals());
  }

  // --- the requests ---------------------------------------------------------------------------

  private static CreateGoalAllocationRequest allocate(UUID target) {
    return CreateGoalAllocationRequest.newBuilder()
        .setKind(GoalAllocationKind.GOAL_ALLOCATION_KIND_ALLOCATE)
        .setTargetGoalId(target.toString())
        .setAmountMinor(100_00L)
        .build();
  }

  private static CreateGoalAllocationRequest move(UUID source, UUID target) {
    return CreateGoalAllocationRequest.newBuilder()
        .setKind(GoalAllocationKind.GOAL_ALLOCATION_KIND_MOVE)
        .setSourceGoalId(source.toString())
        .setTargetGoalId(target.toString())
        .setAmountMinor(10_00L)
        .build();
  }

  private static Response post(Message body) throws Exception {
    return PrudentTest.body(PrudentTest.request(PrudentTest.JSON), PrudentTest.JSON, body)
        .when()
        .post(ALLOCATIONS)
        .andReturn();
  }

  // --- what is stored -------------------------------------------------------------------------

  private static void seedGoal(UUID id, String name) {
    QuarkusTransaction.requiringNew()
        .run(
            () -> {
              GoalEntity goal = new GoalEntity();
              goal.id = id;
              goal.userId = UUID.fromString(ALICE);
              goal.name = name;
              goal.currency = "PLN";
              goal.targetAmountMinor = 10_000_00L;
              goal.createdAt = Instant.parse("2026-10-01T00:00:00Z");
              goal.statusChangedAt = goal.createdAt;
              goal.persist();
            });
  }

  private static long entries() {
    return QuarkusTransaction.requiringNew().call(() -> GoalAllocationEntity.count());
  }

  private static long goals() {
    return QuarkusTransaction.requiringNew().call(() -> GoalEntity.count());
  }

  // --- the gate -------------------------------------------------------------------------------

  /** A database lock held by the test; closing it releases the lock. */
  private static final class Gate implements AutoCloseable {
    private final Connection connection;

    private Gate(Connection connection) {
      this.connection = connection;
    }

    @Override
    public void close() throws SQLException {
      try (connection) {
        connection.rollback();
        connection.setAutoCommit(true);
      }
    }
  }

  /** Stops whatever next locks, rewrites or deletes one goal. */
  private Gate goalRow(UUID id) throws SQLException {
    Connection connection = dataSource.getConnection();
    connection.setAutoCommit(false);
    try (Statement statement = connection.createStatement()) {
      statement.execute("select 1 from prudent_goal where id = '" + id + "' for update");
    }
    return new Gate(connection);
  }

  /**
   * Returns once {@code request} has finished, or {@code sessions} database sessions are waiting for
   * a lock — the request's own among them, since the earlier ones were already counted.
   */
  private void awaitWaiting(Future<?> request, int sessions) throws Exception {
    long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
    while (!request.isDone() && waitingSessions() < sessions) {
      if (System.nanoTime() > deadline) {
        fail("the request neither finished nor waited for a lock");
      }
      Thread.onSpinWait();
      TimeUnit.MILLISECONDS.sleep(20);
    }
  }

  private int waitingSessions() throws SQLException {
    try (Connection connection = dataSource.getConnection();
        PreparedStatement query =
            connection.prepareStatement(
                "select count(*) from pg_stat_activity"
                    + " where datname = current_database() and wait_event_type = 'Lock'");
        ResultSet result = query.executeQuery()) {
      result.next();
      return result.getInt(1);
    }
  }

  private static void assertStatus(int expected, Future<Response> request) throws Exception {
    Response response = request.get(60, TimeUnit.SECONDS);
    assertEquals(expected, response.statusCode(), response.asString());
  }
}

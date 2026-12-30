package prudent;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import javax.sql.DataSource;
import org.eclipse.microprofile.config.ConfigProvider;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Data written on an old schema survives every later migration (jlogicsoftware/prudent#44).
 *
 * <p>Three starting points: the first Prudent schema, the schema the persistent environment was
 * created with, and the newest one of 2026-12-29. The database then goes up one migration at a time,
 * and after each one every row and value that was there is still there and every balance is the
 * literal amount expected, so a failure names the migration that caused it. {@link PocDataReadTest}
 * reads the data of the second one through the application.
 *
 * <p><strong>The third starting point is for migrations not written yet.</strong> It holds what the
 * first two cannot: imported records and their keys, bank numbers, category kinds and an open import.
 * With no later migration it proves only that a repeated migrate leaves the data alone; from the
 * first one on, it guards that data like the other two.
 *
 * <p><strong>When a migration is meant to change old data</strong>, this test fails, and the change
 * is declared here in the same commit, in the {@code for} loop, at that version only:
 *
 * <ul>
 *   <li>a column added: its value for the old rows goes into {@link #ADDED};
 *   <li>a column dropped or renamed: it leaves {@code columns} and {@code contents} is taken again
 *       without it <em>before</em> that migration runs; the new name is then an added column, checked
 *       against literal values for the rows of the data files;
 *   <li>values rewritten, or a new table filled from old rows: the new content is written out as
 *       literals, never read back from the migrated database and taken as right.
 * </ul>
 *
 * The balances stay as they are. One that has to change is a decision of its own, with an ADR.
 *
 * <p>The data is synthetic. No copy of a real database was tested.
 */
@QuarkusTest
class PocDataMigrationTest {

  private static final String DATABASE = "prudent_poc_migration";

  /** Opening plus records, worked out by hand from the data file: account, currency, amount. */
  private static final List<List<String>> FIRST_SCHEMA_BALANCES =
      List.of(
          List.of("Wallet", "EUR", "-1251"), // -1250 - 1
          List.of("Wallet", "PLN", "1487655"), // 1000000 - 12345 + 500000
          List.of("Wallet", "USD", "0"),
          List.of("Żółta karta", "PLN", "9007199254740986"), // 0 + 9007199254740993 - 7
          List.of("Current", "PLN", "-1"), // 5000 - 5001
          List.of("Current", "EUR", "1"));

  private static final List<List<String>> OCTOBER_BALANCES =
      List.of(
          List.of("Wallet", "EUR", "-1251"),
          List.of("Wallet", "PLN", "1461690"), // 1487655 - 3210 + 1000 - 4100 - 20000 + 345
          List.of("Wallet", "USD", "0"),
          List.of("Żółta karta", "PLN", "9007199254740986"),
          List.of("Savings", "PLN", "270000"), // 250000 + 20000
          List.of("Savings", "EUR", "40000"),
          List.of("Current", "PLN", "-1"),
          List.of("Current", "EUR", "1"));

  private static final List<List<String>> DECEMBER_BALANCES =
      List.of(
          List.of("Wallet", "EUR", "-1251"),
          List.of("Wallet", "PLN", "1461690"),
          List.of("Wallet", "USD", "0"),
          List.of("Żółta karta", "PLN", "9007199254740986"),
          List.of("Savings", "PLN", "274000"), // 270000 - 1500 - 1500 + 7000
          List.of("Savings", "EUR", "40000"),
          List.of("Current", "PLN", "-1"),
          List.of("Current", "EUR", "1"));

  /**
   * What a migration gives the rows that were there before it, per added column, as JSON. A
   * migration that adds a column to a table holding data has to be entered here.
   */
  private static final Map<String, String> ADDED =
      Map.ofEntries(
          Map.entry("prudent_account.eligible_for_goals", "false"),
          Map.entry("prudent_account.account_number", "null"),
          Map.entry("prudent_category.archived_at", "null"),
          Map.entry("prudent_category.kind", "0"),
          Map.entry("prudent_record.transfer_id", "null"),
          Map.entry("prudent_record.payee", "null"),
          Map.entry("prudent_record.note", "null"),
          Map.entry("prudent_record.is_correction", "false"),
          Map.entry("prudent_record.plan_id", "null"),
          Map.entry("prudent_record.plan_occurrence_id", "null"),
          Map.entry("prudent_record.import_fingerprint", "null"),
          Map.entry("prudent_record.import_occurrence", "null"));

  /** Numbered per row, so it has no one value; {@link #goalHistory} checks it. */
  private static final String NUMBERED = "prudent_goal_allocation.recorded_seq";

  @Inject DataSource dataSource;

  private String serverUrl;
  private String username;
  private String password;
  private PocDatabase database;

  @BeforeEach
  void createAnEmptyDatabase() throws SQLException {
    username = ConfigProvider.getConfig().getValue("quarkus.datasource.username", String.class);
    password = ConfigProvider.getConfig().getValue("quarkus.datasource.password", String.class);
    try (Connection shared = dataSource.getConnection()) {
      serverUrl = shared.getMetaData().getURL();
    }
    database = PocDatabase.create(serverUrl, username, password, DATABASE);
  }

  @AfterEach
  void dropIt() throws SQLException {
    PocDatabase.drop(serverUrl, username, password, DATABASE);
  }

  @Test
  void dataOfTheFirstSchemaSurvivesEveryMigration() throws Exception {
    database.migrateTo(PocDatabase.FIRST_SCHEMA);
    database.load("poc-first-schema.sql");

    assertNothingChangesAfter(PocDatabase.FIRST_SCHEMA, FIRST_SCHEMA_BALANCES);
  }

  @Test
  void dataOfTheSchemaThePersistentEnvironmentBeganWithSurvivesEveryMigration() throws Exception {
    database.migrateTo(PocDatabase.FIRST_SCHEMA);
    database.load("poc-first-schema.sql");
    database.migrateTo(PocDatabase.OCTOBER_SCHEMA);
    database.load("poc-october-schema.sql");
    // The order the history was read in then.
    List<String> before = goalHistory("created_at DESC, id");
    assertEquals(
        List.of(
            "a9000000-0000-4000-8000-000000000004",
            "a9000000-0000-4000-8000-000000000002",
            "a9000000-0000-4000-8000-000000000003",
            "b9000000-0000-4000-8000-000000000001",
            "a9000000-0000-4000-8000-000000000001"),
        before);

    assertNothingChangesAfter(PocDatabase.OCTOBER_SCHEMA, OCTOBER_BALANCES);

    assertEquals(before, goalHistory("recorded_seq DESC"), "the order the history is read in now");
  }

  @Test
  void dataOfTheDecemberSchemaSurvivesEveryMigrationWrittenSince() throws Exception {
    database.migrateTo(PocDatabase.FIRST_SCHEMA);
    database.load("poc-first-schema.sql");
    database.migrateTo(PocDatabase.OCTOBER_SCHEMA);
    database.load("poc-october-schema.sql");
    database.migrateTo(PocDatabase.DECEMBER_SCHEMA);
    database.load("poc-december-schema.sql");
    // What this starting point is for has to be in the data, or it would guard nothing.
    assertEquals(
        List.of(List.of("1", "2", "3", "2", "3")),
        database.query(
            "SELECT (SELECT count(*) FROM prudent_account WHERE account_number IS NOT NULL),"
                + " (SELECT count(*) FROM prudent_category WHERE kind <> 0),"
                + " (SELECT count(*) FROM prudent_record WHERE import_fingerprint IS NOT NULL),"
                + " (SELECT count(*) FROM prudent_import_session),"
                + " (SELECT count(*) FROM prudent_import_row)"));

    // Nor could it check a column added to a table that is empty here.
    for (Map.Entry<String, List<String>> table : database.contents(database.columns()).entrySet()) {
      if (table.getKey().startsWith("prudent_")) {
        assertFalse(table.getValue().isEmpty(), table.getKey() + " has no row in the data files");
      }
    }

    assertNothingChangesAfter(PocDatabase.DECEMBER_SCHEMA, DECEMBER_BALANCES);
  }

  private void assertNothingChangesAfter(String start, List<List<String>> balances)
      throws Exception {
    Map<String, List<String>> columns = database.columns();
    Map<String, List<String>> contents = database.contents(columns);
    for (String table : List.of("prudent_account", "prudent_record", "users")) {
      assertFalse(contents.get(table).isEmpty(), table + " has data to lose");
    }
    assertEquals(balances, balances(), "before any migration");

    List<String> versions = database.versionsAfter(start);
    // Only the newest starting point may have nothing after it.
    assertFalse(
        versions.isEmpty() && !start.equals(PocDatabase.DECEMBER_SCHEMA),
        "there are migrations to run");
    for (String version : versions) {
      database.migrateTo(version);
      assertUnchanged("after V" + version, columns, contents, balances);
    }

    database.migrateToLatest();
    assertUnchanged("after the deploy's own migrate", columns, contents, balances);
  }

  private void assertUnchanged(
      String when,
      Map<String, List<String>> columns,
      Map<String, List<String>> contents,
      List<List<String>> balances)
      throws SQLException {
    Map<String, List<String>> columnsNow = database.columns();
    for (Map.Entry<String, List<String>> table : columns.entrySet()) {
      List<String> gone = new ArrayList<>(table.getValue());
      gone.removeAll(columnsNow.getOrDefault(table.getKey(), List.of()));
      assertEquals(List.of(), gone, "columns gone from " + table.getKey() + " " + when);
    }
    // Balances first: of two ways to report one defect, the amount says more than the row.
    assertEquals(balances, balances(), "balances " + when);
    Map<String, List<String>> now = database.contents(columns);
    for (String table : columns.keySet()) {
      assertEquals(contents.get(table), now.get(table), table + " " + when);
    }

    Map<String, List<String>> added = new TreeMap<>(columnsNow);
    added.keySet().removeAll(columns.keySet());
    for (Map.Entry<String, List<String>> table : database.contents(added).entrySet()) {
      assertEquals(List.of(), table.getValue(), "the new table " + table.getKey() + " " + when);
    }
    for (String table : columns.keySet()) {
      if (contents.get(table).isEmpty()) {
        continue;
      }
      for (String column : columnsNow.get(table)) {
        String name = table + "." + column;
        if (columns.get(table).contains(column) || name.equals(NUMBERED)) {
          continue;
        }
        String expected = ADDED.get(name);
        assertNotNull(expected, name + " is new " + when + ": say in ADDED what old rows get");
        assertEquals(
            List.of(List.of(expected)),
            database.query(
                "SELECT DISTINCT coalesce(to_jsonb(" + column + ")::text, 'null') FROM " + table),
            name + " of the old rows " + when);
      }
    }
  }

  /** Per account, in the order its currencies are shown: the opening amount plus its records. */
  private List<List<String>> balances() throws SQLException {
    return database.query(
        "SELECT a.name, b.currency, b.amount_minor + coalesce((SELECT sum(r.amount_minor)"
            + " FROM prudent_record r WHERE r.account_id = a.id AND r.currency = b.currency), 0)"
            + " FROM prudent_account a JOIN prudent_account_balance b ON b.account_id = a.id"
            + " ORDER BY a.id, b.position");
  }

  private List<String> goalHistory(String order) throws SQLException {
    return database.query("SELECT id FROM prudent_goal_allocation ORDER BY " + order).stream()
        .map(row -> row.get(0))
        .toList();
  }
}

package prudent.goal;

import io.quarkus.hibernate.orm.panache.PanacheEntityBase;
import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.EnumType;
import jakarta.persistence.Enumerated;
import jakarta.persistence.Id;
import jakarta.persistence.LockModeType;
import jakarta.persistence.Table;
import java.time.Instant;
import java.time.LocalDate;
import java.util.Collection;
import java.util.List;
import java.util.UUID;
import org.hibernate.annotations.JdbcTypeCode;
import org.hibernate.type.SqlTypes;
import prudent.error.PrudentException;

/**
 * The {@code prudent_goal} table — something the user wants to save for (M4,
 * jlogicsoftware/prudent#38, ADR-049). Active-record Panache entity.
 *
 * <p><strong>Not an account and not a record.</strong> Nothing that computes a balance or an
 * analytics total reads this table. See {@code proto/prudent/v1/goals.proto}.
 *
 * <p>A goal is retired, never deleted: there is no delete method here and no route for one, so the
 * envelope history ({@link GoalAllocationEntity}) always has a goal to be read through.
 */
@Entity
@Table(name = "prudent_goal")
public class GoalEntity extends PanacheEntityBase {

  /** Server-minted. A create request carries no id. */
  @Id public UUID id;

  @Column(name = "user_id", nullable = false)
  public UUID userId;

  @Column(nullable = false)
  public String name;

  // char(3), matching the migration. JdbcTypeCode tells Hibernate's schema validation to expect CHAR. Never changed
  // after creation: money set aside for the goal is held in this currency.
  @JdbcTypeCode(SqlTypes.CHAR)
  @Column(nullable = false, length = 3)
  public String currency;

  /** Positive minor units: the amount to reach. */
  @Column(name = "target_amount_minor", nullable = false)
  public long targetAmountMinor;

  /** The day to have reached it by, or {@code null} for an open-ended goal. */
  @Column(name = "target_date")
  public LocalDate targetDate;

  @Enumerated(EnumType.STRING)
  @Column(nullable = false)
  public GoalState status = GoalState.ACTIVE;

  @Column(name = "created_at", nullable = false)
  public Instant createdAt;

  /** When {@link #status} last changed; {@link #createdAt} until it first does. */
  @Column(name = "status_changed_at", nullable = false)
  public Instant statusChangedAt;

  /**
   * Moves the goal to {@code target}, or refuses (409) if {@link GoalState} does not allow it from
   * the current state. The only writer of {@link #status} after creation.
   */
  public void transitionTo(GoalState target, Instant at) {
    if (!status.canMoveTo(target)) {
      throw PrudentException.conflict(
          "A goal that is " + status + " cannot be made " + target + ".");
    }
    status = target;
    statusChangedAt = at;
  }

  /**
   * The caller's goals, optionally narrowed to one state, oldest first and then by id so the order
   * is total and a list does not reshuffle between identical requests.
   */
  public static List<GoalEntity> listOwnedBy(UUID userId, GoalState status) {
    if (status == null) {
      return list("userId = ?1 order by createdAt, id", userId);
    }
    return list("userId = ?1 and status = ?2 order by createdAt, id", userId, status);
  }

  /** One goal, but only if the caller owns it — ownership is part of the lookup. */
  public static GoalEntity findOwned(UUID userId, UUID id) {
    return find("id = ?1 and userId = ?2", id, userId).firstResult();
  }

  /**
   * One goal, but only if the caller owns it, locked for the rest of the transaction. Whatever
   * decides something from a goal's envelope — an entry that must not take it below zero, an
   * archive that needs it empty — locks the goal first, so two requests cannot both read the same
   * balance and both act on it. For one goal only: a caller that needs several takes them with
   * {@link #lockOwned} or {@link #lockOwnedIn}, never one call of this at a time.
   */
  public static GoalEntity findOwnedForUpdate(UUID userId, UUID id) {
    return find("id = ?1 and userId = ?2", id, userId)
        .withLock(LockModeType.PESSIMISTIC_WRITE)
        .firstResult();
  }

  /**
   * The currency of one goal, but only if the caller owns it, or {@code null}. A scalar rather than
   * the entity: a goal read here without a lock and read again under one would keep the state the
   * first read saw, and a goal's currency is the only thing that never changes (ADR-049).
   */
  public static String currencyOfOwned(UUID userId, UUID id) {
    return getEntityManager()
        .createQuery(
            "select g.currency from GoalEntity g where g.id = ?1 and g.userId = ?2", String.class)
        .setParameter(1, id)
        .setParameter(2, userId)
        .getResultStream()
        .findFirst()
        .orElse(null);
  }

  /**
   * Those of the named goals the caller owns, locked for the rest of the transaction.
   *
   * <p><strong>Every path that locks several goals takes them in the database's id order</strong>,
   * by a query that says {@code order by id}: this one, {@link #lockOwnedIn} and
   * {@link #lockAllOwned}. Two transactions then cannot each hold a goal the other waits for. Never
   * order the ids in Java instead: {@link UUID#compareTo} compares signed numbers and Postgres
   * compares unsigned bytes, so the two disagree whenever two ids differ in the high bit.
   */
  public static List<GoalEntity> lockOwned(UUID userId, Collection<UUID> ids) {
    return find("userId = ?1 and id in ?2 order by id", userId, ids)
        .withLock(LockModeType.PESSIMISTIC_WRITE)
        .list();
  }

  /**
   * Every goal the caller has in one currency, locked for the rest of the transaction and taken in
   * the database's id order, as {@link #lockOwned} takes them. An allocation must not
   * exceed the currency's free money, which is the sum over <em>all</em> of those goals'
   * envelopes, so it serializes with every other allocation in the currency — locking only the
   * goal named would let two allocations to different goals each see the same free money.
   */
  public static List<GoalEntity> lockOwnedIn(UUID userId, String currency) {
    return find("userId = ?1 and currency = ?2 order by id", userId, currency)
        .withLock(LockModeType.PESSIMISTIC_WRITE)
        .list();
  }

  /**
   * Every goal the caller has, locked for the rest of the transaction and taken in the database's id
   * order, as {@link #lockOwned} takes them. For the erasure, which removes them all.
   */
  public static List<GoalEntity> lockAllOwned(UUID userId) {
    return find("userId = ?1 order by id", userId)
        .withLock(LockModeType.PESSIMISTIC_WRITE)
        .list();
  }
}

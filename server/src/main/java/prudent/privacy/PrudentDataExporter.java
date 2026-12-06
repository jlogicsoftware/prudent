package prudent.privacy;

import jakarta.enterprise.context.ApplicationScoped;
import jakarta.inject.Inject;
import jakarta.transaction.Transactional;
import java.time.Clock;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import prudent.account.AccountEntity;
import prudent.account.AccountMapper;
import prudent.budget.BudgetCarryResetEntity;
import prudent.budget.BudgetEntity;
import prudent.budget.BudgetMapper;
import prudent.category.CategoryEntity;
import prudent.category.CategoryMapper;
import prudent.goal.GoalAllocationEntity;
import prudent.goal.GoalAllocationMapper;
import prudent.goal.GoalEntity;
import prudent.goal.GoalMapper;
import prudent.imports.ImportMapper;
import prudent.imports.ImportRowEntity;
import prudent.imports.ImportSessionEntity;
import prudent.plan.OccurrenceMapper;
import prudent.plan.PlanClock;
import prudent.plan.PlanEntity;
import prudent.plan.PlanMapper;
import prudent.plan.PlanOccurrenceEntity;
import prudent.proto.v1.DataExport;
import prudent.proto.v1.ExportImportKey;
import prudent.proto.v1.ExportOccurrenceRead;
import prudent.proto.v1.ExportProfile;
import prudent.record.RecordEntity;
import prudent.record.RecordMapper;
import prudent.settings.SettingsEntity;
import prudent.settings.SettingsMapper;
import zen.identity.user.User;

/**
 * Assembles one {@link DataExport}: everything Prudent stores for a user, in the wire shapes the
 * rest of the API already speaks.
 *
 * <p><strong>It reuses the resources' mappers instead of writing a second set.</strong> A second
 * spelling of a record or an account in an export is a second shape someone has to keep equal to
 * the first, and the export would be the one nobody notices drifting. What it does <em>not</em>
 * reuse is the resources' list queries, which several narrow by lifecycle state or period: an
 * export that inherited "active goals only" would silently be "my data minus what the screens
 * show". Each list below is therefore every row the user owns, read through the entity's
 * unfiltered finder.
 *
 * <p><strong>Completeness is asserted, not hoped for.</strong> {@code PrivacyCoverageTest} seeds
 * every table that carries a {@code user_id}, found from the database's own schema, and fails when
 * one of them does not come back out of here.
 */
@ApplicationScoped
public class PrudentDataExporter {

  /** The layout version of {@link DataExport}; see the field's comment in {@code privacy.proto}. */
  static final int FORMAT_VERSION = 1;

  @Inject AccountMapper accounts;
  @Inject CategoryMapper categories;
  @Inject RecordMapper records;
  @Inject PlanMapper plans;
  @Inject OccurrenceMapper occurrences;
  @Inject BudgetMapper budgets;
  @Inject GoalMapper goals;
  @Inject GoalAllocationMapper allocations;
  @Inject ImportMapper imports;
  @Inject SettingsMapper settings;
  @Inject PlanClock planClock;
  @Inject Clock clock;

  /**
   * Reads everything {@code userId} owns.
   *
   * @param userId the person whose data this is
   * @return the document, with an empty list for anything the user has none of
   */
  @Transactional
  public DataExport export(UUID userId) {
    DataExport.Builder export =
        DataExport.newBuilder()
            .setFormatVersion(FORMAT_VERSION)
            .setExportedAtMs(clock.millis());

    User user = User.findById(userId);
    if (user != null) {
      ExportProfile.Builder profile =
          ExportProfile.newBuilder()
              .setEmail(user.email)
              .setDisplayName(nullToEmpty(user.displayName))
              .setNickname(nullToEmpty(user.nickname))
              .setLanguage(nullToEmpty(user.language));
      if (user.createdAt != null) {
        profile.setCreatedAtMs(user.createdAt.toInstant().toEpochMilli());
      }
      export.setProfile(profile);
    }

    SettingsEntity stored = SettingsEntity.findOwned(userId);
    if (stored != null) {
      export.setSettings(settings.toProto(stored));
    }

    export.addAllAccounts(
        accounts
            .toListResponse(
                AccountEntity.listOwnedBy(userId), RecordEntity.netByAccountForUser(userId))
            .getAccountsList());
    CategoryEntity.listOwnedBy(userId).forEach(c -> export.addCategories(categories.toProto(c)));
    for (RecordEntity record : RecordEntity.listOwnedBy(userId)) {
      export.addRecords(records.toProto(record));
      // The statement-import key travels beside the record, not on it: `Record` is every API
      // answer's shape and the key never goes on the wire there (ADR-091). Both columns are set
      // together or neither is (a CHECK), so one test is enough.
      if (record.importFingerprint != null) {
        export.addRecordImportKeys(
            ExportImportKey.newBuilder()
                .setRecordId(record.id.toString())
                .setFingerprint(record.importFingerprint)
                .setOccurrence(record.importOccurrence));
      }
    }

    for (PlanEntity plan : PlanEntity.listOwnedBy(userId)) {
      export.addPlans(plans.toProto(plan));
      // An occurrence's status is reckoned as of its plan's own today, as everywhere else.
      LocalDate today = plan.rule().today(planClock.now());
      for (PlanOccurrenceEntity occurrence : PlanOccurrenceEntity.listForPlan(userId, plan.id)) {
        export.addOccurrences(occurrences.toProto(occurrence, plan, today));
        // The read mark travels beside the occurrence, not on it: `PlanOccurrence` is every
        // occurrence answer's shape and a read mark is the person's own bookkeeping (ADR-164). The
        // column holds microseconds and the wire carries milliseconds; truncating a read mark loses
        // nothing anyone can see (ADR-167).
        if (occurrence.reminderReadAt != null) {
          export.addOccurrenceReads(
              ExportOccurrenceRead.newBuilder()
                  .setOccurrenceId(occurrence.id.toString())
                  .setReminderReadAtMs(occurrence.reminderReadAt.toEpochMilli()));
        }
      }
    }

    BudgetEntity.listOwnedBy(userId, null, null).forEach(b -> export.addBudgets(budgets.toProto(b)));
    // Every reset, revoked ones included: the history is never deleted, only marked.
    List<BudgetCarryResetEntity> resets =
        new ArrayList<>(
            BudgetCarryResetEntity.<BudgetCarryResetEntity>list(
                "userId = ?1 order by createdAt, id", userId));
    resets.forEach(r -> export.addCarryOverResets(budgets.toProto(r)));

    GoalEntity.listOwnedBy(userId, null).forEach(g -> export.addGoals(goals.toProto(g)));
    GoalAllocationEntity.history(userId, null)
        .forEach(a -> export.addGoalAllocations(allocations.toProto(a)));

    // Sessions in every state, without rows; the rows still held are a list of their own, each
    // naming its session (ADR-089).
    ImportSessionEntity.listOwnedBy(userId, null)
        .forEach(s -> export.addImportSessions(imports.toProto(s)));
    ImportRowEntity.listOwnedBy(userId).forEach(r -> export.addImportRows(imports.toProto(r)));

    return export.build();
  }

  private static String nullToEmpty(String value) {
    return value == null ? "" : value;
  }
}

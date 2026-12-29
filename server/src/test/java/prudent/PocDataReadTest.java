package prudent;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.protobuf.Message;
import io.quarkus.test.common.DevServicesContext;
import io.quarkus.test.common.QuarkusTestResourceLifecycleManager;
import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.QuarkusTestProfile;
import io.quarkus.test.junit.TestProfile;
import io.quarkus.test.security.TestSecurity;
import io.restassured.response.Response;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;
import org.junit.jupiter.api.Test;
import prudent.proto.v1.Account;
import prudent.proto.v1.AccountType;
import prudent.proto.v1.BudgetSummaryResponse;
import prudent.proto.v1.CategoryBudgetSummary;
import prudent.proto.v1.CategoryKind;
import prudent.proto.v1.CategorySpend;
import prudent.proto.v1.CurrencyFreeMoney;
import prudent.proto.v1.GetFreeMoneyResponse;
import prudent.proto.v1.GoalAllocation;
import prudent.proto.v1.GoalGuidance;
import prudent.proto.v1.GoalProgress;
import prudent.proto.v1.ListAccountsResponse;
import prudent.proto.v1.ListCategoriesResponse;
import prudent.proto.v1.ListGoalAllocationsResponse;
import prudent.proto.v1.ListGoalProgressResponse;
import prudent.proto.v1.ListOccurrencesResponse;
import prudent.proto.v1.ListPlansResponse;
import prudent.proto.v1.ListRecordsResponse;
import prudent.proto.v1.ListRemindersResponse;
import prudent.proto.v1.OccurrenceStatus;
import prudent.proto.v1.Plan;
import prudent.proto.v1.Record;
import prudent.proto.v1.Settings;
import prudent.proto.v1.SpendByCategoryResponse;

/**
 * Today's application starts on a database of 2026-10-22, upgrades it with its own Flyway, and
 * answers with the amounts that were there (jlogicsoftware/prudent#44).
 *
 * <p>{@link PocDataMigrationTest} proves the stored values do not change. This proves they still
 * mean the same: balances, spending, budgets, envelopes and plans are calculated by the code, so a
 * changed rule would change an answer with every row intact. Expected amounts are worked out by hand
 * from the data files. The tests only read, because they share one database.
 */
@QuarkusTest
@TestProfile(PocDataReadTest.OnAnOldDatabase.class)
class PocDataReadTest {

  private static final String WALLET = "a0000000-0000-4000-8000-000000000001";
  private static final String SAVINGS = "a0000000-0000-4000-8000-000000000003";
  private static final String FOOD = "a1000000-0000-4000-8000-000000000001";
  private static final String HOLIDAY = "a8000000-0000-4000-8000-000000000001";
  private static final String BIKE = "a8000000-0000-4000-8000-000000000002";

  /** The application's datasource is a database that already holds the old schema and data. */
  public static class OnAnOldDatabase implements QuarkusTestProfile {
    @Override
    public List<TestResourceEntry> testResources() {
      return List.of(new TestResourceEntry(OldDatabase.class));
    }
  }

  /** Builds that database in the Dev Services Postgres before the application starts. */
  public static class OldDatabase
      implements QuarkusTestResourceLifecycleManager, DevServicesContext.ContextAware {

    private static final String DATABASE = "prudent_poc_read";

    private Map<String, String> devServices;

    @Override
    public void setIntegrationTestContext(DevServicesContext context) {
      devServices = context.devServicesProperties();
    }

    @Override
    public Map<String, String> start() {
      try {
        PocDatabase database =
            PocDatabase.create(
                devServices.get("quarkus.datasource.jdbc.url"),
                devServices.get("quarkus.datasource.username"),
                devServices.get("quarkus.datasource.password"),
                DATABASE);
        database.migrateTo(PocDatabase.FIRST_SCHEMA);
        database.load("poc-first-schema.sql");
        database.migrateTo(PocDatabase.OCTOBER_SCHEMA);
        database.load("poc-october-schema.sql");
        return Map.of("quarkus.datasource.jdbc.url", database.url());
      } catch (Exception e) {
        throw new IllegalStateException("The old database could not be built", e);
      }
    }

    @Override
    public void stop() {
      try {
        PocDatabase.drop(
            devServices.get("quarkus.datasource.jdbc.url"),
            devServices.get("quarkus.datasource.username"),
            devServices.get("quarkus.datasource.password"),
            DATABASE);
      } catch (Exception e) {
        throw new IllegalStateException("The old database could not be dropped", e);
      }
    }
  }

  @SuppressWarnings("unchecked")
  private static <M extends Message> M get(String path, M type) throws Exception {
    Response response = PrudentTest.request(PrudentTest.JSON).when().get(path).andReturn();
    assertEquals(200, response.statusCode(), path + ": " + response.asString());
    return (M) PrudentTest.decode(PrudentTest.JSON, response, type.newBuilderForType()).build();
  }

  private static Map<String, List<String>> balances() throws Exception {
    return get("/api/v1/accounts", ListAccountsResponse.getDefaultInstance())
        .getAccountsList()
        .stream()
        .collect(
            Collectors.toMap(
                Account::getName,
                account ->
                    account.getBalancesList().stream()
                        .map(b -> b.getCurrency() + " " + b.getAmountMinor())
                        .toList()));
  }

  @Test
  @TestSecurity(user = PrudentTest.ALICE)
  void everyBalanceIsWhatItWas() throws Exception {
    assertEquals(
        Map.of(
            "Wallet", List.of("EUR -1251", "PLN 1461690", "USD 0"),
            "Żółta karta", List.of("PLN 9007199254740986"),
            "Savings", List.of("PLN 270000", "EUR 40000")),
        balances());
  }

  @Test
  @TestSecurity(user = PrudentTest.BOB)
  void theOtherPersonsBalanceIsWhatItWas() throws Exception {
    assertEquals(Map.of("Current", List.of("PLN -1", "EUR 1")), balances());
    assertEquals(
        "PLN", get("/api/v1/settings", Settings.getDefaultInstance()).getMainCurrency());
  }

  @Test
  @TestSecurity(user = PrudentTest.ALICE)
  void accountsCategoriesAndSettingsKeepTheirMeaning() throws Exception {
    Map<String, Account> accounts =
        get("/api/v1/accounts", ListAccountsResponse.getDefaultInstance()).getAccountsList().stream()
            .collect(Collectors.toMap(Account::getName, a -> a));
    Account card = accounts.get("Żółta karta");
    assertEquals(AccountType.ACCOUNT_TYPE_CARD, card.getType());
    assertEquals(
        List.of(false, false, false, true, false, ""),
        List.of(
            card.getIsDefault(), card.getIsActive(), card.getIncludeInTotal(),
            card.getIncludeInOverview(), card.getEligibleForGoals(), card.getAccountNumber()));
    assertTrue(accounts.get("Wallet").getIsDefault());
    assertTrue(accounts.get("Savings").getEligibleForGoals());

    // An old category has no kind, so it takes both an expense and an income, as it did.
    assertEquals(
        Map.of(
            "Food", List.of(CategoryKind.CATEGORY_KIND_UNSPECIFIED, false),
            "Work", List.of(CategoryKind.CATEGORY_KIND_UNSPECIFIED, false),
            "Cinema", List.of(CategoryKind.CATEGORY_KIND_UNSPECIFIED, true)),
        get("/api/v1/categories", ListCategoriesResponse.getDefaultInstance())
            .getCategoriesList()
            .stream()
            .collect(Collectors.toMap(c -> c.getTitle(), c -> List.of(c.getKind(), c.getArchived()))));
    assertEquals("EUR", get("/api/v1/settings", Settings.getDefaultInstance()).getMainCurrency());
  }

  @Test
  @TestSecurity(user = PrudentTest.ALICE)
  void everyRecordIsListedWithItsAmountAndKind() throws Exception {
    Map<String, Record> records =
        get("/api/v1/records", ListRecordsResponse.getDefaultInstance()).getRecordsList().stream()
            .collect(Collectors.toMap(r -> r.getId().substring(r.getId().length() - 1), r -> r));

    assertEquals(
        Map.ofEntries(
            Map.entry("1", "2026-08-17 PLN -12345"),
            Map.entry("2", "2026-08-18 PLN 500000"),
            Map.entry("3", "2026-08-18 EUR -1"),
            Map.entry("4", "2026-08-19 PLN 9007199254740993"),
            Map.entry("5", "2026-08-31 PLN -7"),
            Map.entry("6", "2026-10-07 PLN -3210"),
            Map.entry("7", "2026-09-20 PLN 1000"),
            Map.entry("8", "2026-09-06 PLN -4100"),
            Map.entry("9", "2026-09-30 PLN -20000"),
            Map.entry("a", "2026-09-30 PLN 20000"),
            Map.entry("b", "2026-10-01 PLN 345")),
        records.entrySet().stream()
            .collect(
                Collectors.toMap(
                    Map.Entry::getKey,
                    e ->
                        e.getValue().getDate() + " " + e.getValue().getCurrency() + " "
                            + e.getValue().getAmountMinor())));
    for (Map.Entry<String, Record> entry : records.entrySet()) {
      String id = entry.getKey();
      Record record = entry.getValue();
      assertEquals(id.equals("b"), record.getIsCorrection(), "correction " + id);
      assertEquals("9a".contains(id), record.hasTransferId(), "transfer " + id);
      assertEquals(id.equals("8"), record.hasPlanOccurrenceId(), "confirmation " + id);
      assertEquals(!"9ab".contains(id), record.hasCategoryId(), "category " + id);
    }
    assertEquals("Stall 4", records.get("6").getPayee());
    assertEquals("line one\nline two", records.get("6").getNote());
  }

  @Test
  @TestSecurity(user = PrudentTest.ALICE)
  void spendingAndTheBudgetAreWhatTheyWere() throws Exception {
    SpendByCategoryResponse august =
        get(
            "/api/v1/analytics/spend-by-category?year=2026&month=8&currency=PLN",
            SpendByCategoryResponse.getDefaultInstance());
    assertEquals(
        List.of(CategorySpend.newBuilder().setCategoryId(FOOD).setAmountMinor(12352).build()),
        august.getItemsList());

    BudgetSummaryResponse october =
        get(
            "/api/v1/budgets/summary?month=2026-10&currency=PLN",
            BudgetSummaryResponse.getDefaultInstance());
    // August is behind the live reset, so only September carries: 10000 - 4100 + 1000 = 6900.
    assertEquals(
        List.of(
            CategoryBudgetSummary.newBuilder()
                .setCategoryId(FOOD)
                .setPlanMinor(12000)
                .setActualMinor(3210)
                .setCarryOverMinor(6900)
                .setRemainingMinor(15690)
                .setCarryOverResetMonth("2026-09")
                .build()),
        october.getItemsList());
  }

  @Test
  @TestSecurity(user = PrudentTest.ALICE)
  void envelopesFreeMoneyAndTheGoalHistoryAreWhatTheyWere() throws Exception {
    Map<String, CurrencyFreeMoney> free =
        get("/api/v1/goal-allocations/free-money", GetFreeMoneyResponse.getDefaultInstance())
            .getCurrenciesList()
            .stream()
            .collect(Collectors.toMap(CurrencyFreeMoney::getCurrency, c -> c));
    CurrencyFreeMoney pln = free.get("PLN");
    assertEquals(
        List.of(270000L, 32500L, 237500L),
        List.of(pln.getEligibleMinor(), pln.getAllocatedMinor(), pln.getFreeMinor()));
    assertEquals(List.of(SAVINGS), pln.getEligibleAccountIdsList());
    assertEquals(40000, free.get("EUR").getFreeMinor());

    Map<String, GoalProgress> progress =
        get("/api/v1/goals/progress?asOf=2026-12-31", ListGoalProgressResponse.getDefaultInstance())
            .getGoalsList()
            .stream()
            .collect(Collectors.toMap(GoalProgress::getGoalId, g -> g));
    GoalProgress holiday = progress.get(HOLIDAY);
    assertEquals(28500, holiday.getAllocatedMinor()); // 30000 + 1000 - 2500
    assertEquals(71500, holiday.getRemainingMinor());
    assertEquals(28, holiday.getProgressPercent());
    assertEquals(GoalGuidance.GOAL_GUIDANCE_CONTRIBUTION, holiday.getGuidance());
    assertEquals(9, holiday.getMonthsRemaining());
    assertEquals(7945, holiday.getMonthlyContributionMinor()); // 71500 / 9, rounded up
    assertEquals(4000, progress.get(BIKE).getAllocatedMinor()); // 5000 - 1000

    assertEquals(
        List.of(
            "a9000000-0000-4000-8000-000000000004",
            "a9000000-0000-4000-8000-000000000002",
            "a9000000-0000-4000-8000-000000000003",
            "a9000000-0000-4000-8000-000000000001"),
        get("/api/v1/goal-allocations", ListGoalAllocationsResponse.getDefaultInstance())
            .getAllocationsList()
            .stream()
            .map(GoalAllocation::getId)
            .toList());
  }

  @Test
  @TestSecurity(user = PrudentTest.ALICE)
  void plansOccurrencesAndRemindersAreWhatTheyWere() throws Exception {
    Map<String, Plan> plans =
        get("/api/v1/plans", ListPlansResponse.getDefaultInstance()).getPlansList().stream()
            .collect(Collectors.toMap(Plan::getTitle, p -> p));
    assertEquals(-4000, plans.get("Meal kit").getAmountMinor());
    assertEquals(WALLET, plans.get("Meal kit").getAccountId());
    assertTrue(plans.get("Meal kit").getReminder().getEnabled());
    assertEquals(3, plans.get("Meal kit").getReminder().getLeadDays());
    assertEquals(false, plans.get("Refund due").getReminder().getEnabled());
    assertEquals(1, plans.get("Refund due").getReminder().getLeadDays());

    // Both dates are past, so this holds on any later day. The completed and the skipped date of the
    // same plan are not here, and none was generated a second time.
    assertEquals(
        Map.of(
            "a4000000-0000-4000-8000-000000000004", "2026-10-20 100",
            "a4000000-0000-4000-8000-000000000003", "2026-11-05 -4000"),
        get("/api/v1/occurrences/overdue", ListOccurrencesResponse.getDefaultInstance())
            .getOccurrencesList()
            .stream()
            .peek(o -> assertEquals(OccurrenceStatus.OCCURRENCE_STATUS_OVERDUE, o.getStatus()))
            .collect(
                Collectors.toMap(
                    o -> o.getId(), o -> o.getOccurrenceDate() + " " + o.getAmountMinor())));

    assertEquals(
        List.of("a4000000-0000-4000-8000-000000000003 read=true"),
        get("/api/v1/reminders", ListRemindersResponse.getDefaultInstance())
            .getRemindersList()
            .stream()
            .map(r -> r.getOccurrence().getId() + " read=" + r.getRead())
            .toList());
  }
}

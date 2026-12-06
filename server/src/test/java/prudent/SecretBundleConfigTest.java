package prudent;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.smallrye.config.EnvConfigSource;
import io.smallrye.config.PropertiesConfigSource;
import io.smallrye.config.SmallRyeConfig;
import io.smallrye.config.SmallRyeConfigBuilder;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.NoSuchElementException;
import java.util.TreeSet;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Proves how the two secret bundles (ADR-154, ADR-172) reach Prudent's configuration, against
 * Prudent's own {@code application.properties} read from {@code src/main/resources} with the {@code
 * prod} profile active.
 *
 * <p>The deploy mounts one Secret Manager secret on each of two resources as {@code
 * /work/config/application.properties}: {@code PRUDENT_SECRETS} on the service and {@code
 * PRUDENT_SECRETS_MIGRATE} on the migration job. Quarkus loads that file at ordinal 260, above the
 * jar's own {@code application.properties} (250) and below environment variables (300), and every
 * {@code ${DB_PASSWORD}}-style reference resolves against it. The claims that rest on that, each of
 * which fails silently when wrong:
 *
 * <ul>
 *   <li><strong>the service holds no DDL credential and still has a complete configuration.</strong>
 *       The DDL role ({@code DB_USERNAME}, {@code DB_PASSWORD}) bypasses row-level security, and
 *       only the migration job uses it (jlogicsoftware/prudent#156). Before this was held the
 *       {@code %prod.quarkus.flyway.*} properties had no default, so a service started without the
 *       pair failed at boot on a value it never uses, and the deploy handed it the pair to avoid
 *       that. Here every property of the service's configuration is resolved, and none of them
 *       comes out as a DDL value;
 *   <li><strong>the migration job connects as the DDL role</strong>, for the datasource and for
 *       Flyway, with a file that holds no {@code APP_DB_*}, and its configuration is complete too;
 *   <li><strong>a job given the service's file would not migrate</strong>, which is why the deploy
 *       and {@code verify:deploy} refuse it by name: its datasource would open as {@code
 *       zen_runtime}, which cannot do DDL, and Flyway would have no role at all;
 *   <li>every secret reaches the property that uses it, and a key missing from a file leaves a
 *       default empty without a word, which is why the deploy reads the bundles before it does
 *       anything.
 * </ul>
 *
 * <p>No Quarkus boot is needed, and none would show this: the question is how SmallRye resolves the
 * names, and a {@code @QuarkusTest} runs in the {@code test} profile, where these lines are not even
 * selected. {@code task test:native} shows the other half, a serving container started with no DDL
 * credential, in the real image.
 */
class SecretBundleConfigTest {

  /**
   * What the bundles hold, as jZen's {@code zen-secrets.py} writes them: {@code
   * src/test/resources/secret-bundle.properties} (the service's) and {@code
   * secret-bundle-migrate.properties} (the job's) are that script's own {@code render} output, and
   * {@code scripts/test_secret_bundle.py} fails when they stop being so. The awkward values are on
   * purpose: a backslash, a {@code #} and {@code =} inside a value, a leading space, a {@code $}.
   */
  private static final String SERVICE_BUNDLE =
      read(resolve("src/test/resources/secret-bundle.properties"));

  private static final String MIGRATE_BUNDLE =
      read(resolve("src/test/resources/secret-bundle-migrate.properties"));

  private static final String DDL_USERNAME = "postgres.ref";
  private static final String DDL_PASSWORD = "ddl\\pass=word # not a comment";

  private static final Path APPLICATION_PROPERTIES = resolve("src/main/resources/application.properties");
  private static final Path TASKFILE = resolve("../Taskfile.yml");
  private static final Path SECRET_BUNDLE_SCRIPT = resolve("../scripts/secret_bundle.sh");

  /**
   * The public values with no default in {@code %prod}, which the deploy passes to the job and the
   * service alike as plain variables (they are literals, not secrets, ADR-070, ADR-085).
   */
  private static final Map<String, String> PUBLIC =
      Map.of(
          "SMTP_HOST", "smtp.example.org",
          "SMTP_FROM", "noreply@example.org",
          "SUPABASE_KEY", "sb_publishable_test",
          "AUTH_REDIRECT_URIS", "https://example.org/auth/callback");

  /**
   * Properties only a serving process reads, which the migration job's file does not carry. The
   * native smoke starts the real image as the job without them and it migrates and exits 0
   * ({@code task test:native}, migrate-only), so they are not a precondition of the job.
   */
  private static final List<String> SERVING_ONLY =
      List.of("zen.jobs.trigger.token", "prudent.supabase.secret-key");

  /**
   * A path under this module, from Maven's {@code basedir} rather than the working directory, so the
   * test does not depend on where the JVM was started. The Taskfile and the script are the module's
   * siblings in the repository, which is a fact of the layout and not of the invocation.
   */
  private static Path resolve(String relative) {
    return Path.of(System.getProperty("basedir", ".")).resolve(relative).normalize();
  }

  private static String read(Path file) {
    try {
      return Files.readString(file, StandardCharsets.UTF_8);
    } catch (IOException e) {
      throw new IllegalStateException(file.toAbsolutePath() + " cannot be read", e);
    }
  }

  @TempDir Path dir;

  private SmallRyeConfig config(String bundle, Map<String, String> env) throws IOException {
    Path file = dir.resolve("config").resolve("application.properties");
    Files.createDirectories(file.getParent());
    Files.writeString(file, bundle, StandardCharsets.UTF_8);
    Map<String, String> all = new HashMap<>(PUBLIC);
    all.putAll(env);
    return new SmallRyeConfigBuilder()
        .addDefaultInterceptors()
        .withProfile("prod")
        .withSources(new PropertiesConfigSource(APPLICATION_PROPERTIES.toUri().toURL(), 250))
        .withSources(new PropertiesConfigSource(file.toUri().toURL(), 260))
        .withSources(new EnvConfigSource(all, 300))
        .build();
  }

  private SmallRyeConfig service() throws IOException {
    return config(SERVICE_BUNDLE, Map.of());
  }

  private SmallRyeConfig job() throws IOException {
    return config(MIGRATE_BUNDLE, jobEnvironment());
  }

  /**
   * The mail placeholder, which is the one thing besides its file that the migration job is given
   * (the image fails configuration validation without a mail login, and the job never sends mail).
   * Read from the two places that state it, the deploy task's {@code JOB_UNUSED_SMTP_*} assignments
   * and {@code scripts/secret_bundle.sh}'s {@code JOB_PLACEHOLDER}, so the test cannot drift from
   * what is deployed.
   */
  private static Map<String, String> jobEnvironment() throws IOException {
    assertTrue(Files.isRegularFile(TASKFILE), TASKFILE.toAbsolutePath() + " is not where the test expects it");
    Matcher placeholder =
        Pattern.compile("^JOB_PLACEHOLDER=(\\S+)$", Pattern.MULTILINE)
            .matcher(read(SECRET_BUNDLE_SCRIPT));
    assertTrue(placeholder.find(), "scripts/secret_bundle.sh no longer names JOB_PLACEHOLDER");
    Matcher m =
        Pattern.compile(
                "^\\s*JOB_UNUSED_SMTP_\\w+=\"([A-Z_]+)=\\$\\(sh scripts/secret_bundle\\.sh placeholder\\)\"\\s*$",
                Pattern.MULTILINE)
            .matcher(read(TASKFILE));
    Map<String, String> env = new HashMap<>();
    while (m.find()) {
      env.put(m.group(1), placeholder.group(1));
    }
    assertEquals(
        java.util.Set.of("SMTP_USERNAME", "SMTP_PASSWORD"),
        env.keySet(),
        "deploy:cloudrun must give the migration job exactly the mail placeholders, and no APP_DB_*");
    return env;
  }

  /**
   * Every property of the configuration that cannot be resolved, which at boot is a failure on a
   * value the process reads. Walks the property names the profile exposes and asks for each one's
   * value, so an expression with no default and no source ({@code ${DB_USERNAME}}) is found.
   */
  private static List<String> unresolved(SmallRyeConfig config) {
    List<String> names = new ArrayList<>();
    for (String name : config.getPropertyNames()) {
      try {
        // getValue(name, String) throws for an expression that cannot be expanded; getConfigValue
        // answers a null value instead, which would read as resolved.
        config.getValue(name, String.class);
      } catch (NoSuchElementException e) {
        names.add(name);
      }
    }
    return names;
  }

  /** Every resolved value of the configuration, to prove something does not appear among them. */
  private static List<String> allValues(SmallRyeConfig config) {
    List<String> values = new ArrayList<>();
    for (String name : config.getPropertyNames()) {
      try {
        String v = config.getConfigValue(name).getValue();
        if (v != null) {
          values.add(v);
        }
      } catch (NoSuchElementException e) {
        // reported by unresolved(), not here
      }
    }
    return values;
  }

  // ---- the bundle files themselves

  @Test
  void theBundleFilesSupplyEverySecretWithTheScriptsEscaping() throws IOException {
    SmallRyeConfig service = service();
    assertEquals(" runtime$pass", service.getValue("APP_DB_PASSWORD", String.class));
    assertEquals("tok+en/==", service.getValue("ZEN_JOBS_TRIGGER_TOKEN", String.class));
    SmallRyeConfig job = job();
    assertEquals(DDL_PASSWORD, job.getValue("DB_PASSWORD", String.class));
  }

  @Test
  void eachSecretReachesThePropertyThatUsesIt() throws IOException {
    SmallRyeConfig service = service();
    assertEquals("sb_secret_abc", service.getValue("prudent.supabase.secret-key", String.class));
    assertEquals("tok+en/==", service.getValue("zen.jobs.trigger.token", String.class));
    assertEquals("smtp-user", service.getValue("quarkus.mailer.username", String.class));
    assertEquals("smtp-pass", service.getValue("quarkus.mailer.password", String.class));
    assertEquals(
        "jdbc:postgresql://pooler:5432/postgres",
        service.getValue("quarkus.datasource.jdbc.url", String.class));
    SmallRyeConfig job = job();
    assertEquals(
        "jdbc:postgresql://pooler:5432/postgres",
        job.getValue("quarkus.datasource.jdbc.url", String.class));
    assertEquals(
        "jdbc:postgresql://pooler:5432/postgres", job.getValue("quarkus.flyway.jdbc-url", String.class));
  }

  @Test
  void aKeyMissingFromTheServiceFileLeavesTheAdminKeyAndTheJobsTokenEmptyWithoutAFailure()
      throws IOException {
    // The reason the deploy reads the bundles before it does anything (ADR-154): a per-key
    // --set-secrets refused a missing secret, and a file does not. These two have an empty default,
    // so the application boots; admin calls then fail, and the jobs endpoint rejects every tick.
    String without =
        SERVICE_BUNDLE
            .replace("SUPABASE_SECRET_KEY=sb_secret_abc\n", "")
            .replace("ZEN_JOBS_TRIGGER_TOKEN=tok+en/==\n", "");
    SmallRyeConfig config = config(without, Map.of());
    assertEquals("", config.getConfigValue("prudent.supabase.secret-key").getValue());
    assertEquals("", config.getConfigValue("zen.jobs.trigger.token").getValue());
  }

  // ---- the service holds no DDL credential (#156)

  @Test
  void theServiceConfigurationIsCompleteWithNoDdlCredentialInIt() throws IOException {
    // The bug of #156: with no default on %prod.quarkus.flyway.username and .password, the service
    // could not be configured without the DDL pair, so the deploy gave it the pair.
    assertEquals(List.of(), unresolved(service()));
  }

  @Test
  void theServiceServesAsTheLeastPrivilegeRole() throws IOException {
    SmallRyeConfig config = service();
    assertEquals("zen_runtime.ref", config.getValue("quarkus.datasource.username", String.class));
    assertEquals(" runtime$pass", config.getValue("quarkus.datasource.password", String.class));
  }

  @Test
  void noPropertyOfTheServiceResolvesToADdlValue() throws IOException {
    // Not only that the pair is absent from its file: nothing the service's configuration holds, in
    // any property, is the DDL role's name or password. What is left of the Flyway properties, which
    // the service never uses (migrate-at-start=false) but still has to be able to configure, is a name
    // that is no role.
    SmallRyeConfig config = service();
    List<String> values = allValues(config);
    assertFalse(values.contains(DDL_USERNAME));
    assertFalse(values.contains(DDL_PASSWORD));
    assertEquals("no-ddl-role", config.getValue("quarkus.flyway.username", String.class));
    assertEquals("no-ddl-role", config.getValue("quarkus.flyway.password", String.class));
    assertTrue(config.getOptionalValue("DB_USERNAME", String.class).isEmpty());
    assertTrue(config.getOptionalValue("DB_PASSWORD", String.class).isEmpty());
  }

  @Test
  void aServiceFileWithoutTheRuntimeRoleFailsClosedInsteadOfServingAsTheDdlRole() throws IOException {
    // Before, a missing APP_DB_* fell back to DB_* and the service served as the DDL role, quietly.
    // Now there is no DB_* to fall back to: the datasource has no role, which stops the boot.
    String without =
        SERVICE_BUNDLE
            .replace("APP_DB_USERNAME=zen_runtime.ref\n", "")
            .replace("APP_DB_PASSWORD=\\ runtime$pass\n", "");
    List<String> bad = unresolved(config(without, Map.of()));
    assertTrue(bad.contains("quarkus.datasource.username"), bad.toString());
    assertTrue(bad.contains("quarkus.datasource.password"), bad.toString());
  }

  // ---- the migration job connects as the DDL role

  @Test
  void theMigrationJobConfigurationIsComplete() throws IOException {
    // Including the mail login, which the image needs a value for and the job is given as a
    // placeholder: without it these two would be unresolved (next test).
    List<String> bad = new ArrayList<>(unresolved(job()));
    bad.removeAll(SERVING_ONLY);
    assertEquals(List.of(), bad);
  }

  @Test
  void theMigrationJobConnectsAsTheDdlRoleForTheDatasourceAndForFlyway() throws IOException {
    // The job's file holds no APP_DB_*, so `${APP_DB_USERNAME:${DB_USERNAME}}` falls back to DB_*.
    SmallRyeConfig config = job();
    assertEquals(DDL_USERNAME, config.getValue("quarkus.datasource.username", String.class));
    assertEquals(DDL_PASSWORD, config.getValue("quarkus.datasource.password", String.class));
    assertEquals(DDL_USERNAME, config.getValue("quarkus.flyway.username", String.class));
    assertEquals(DDL_PASSWORD, config.getValue("quarkus.flyway.password", String.class));
  }

  @Test
  void theJobIsGivenNoRealMailCredentialAndCannotBootWithoutAPlaceholder() throws IOException {
    SmallRyeConfig config = job();
    assertEquals(
        new TreeSet<>(jobEnvironment().values()).first(),
        config.getValue("quarkus.mailer.username", String.class));
    assertFalse(allValues(config).contains("smtp-user"));
    assertFalse(allValues(config).contains("smtp-pass"));
    // Without them the configuration cannot be resolved: this is why the job is given them at all.
    List<String> bad = unresolved(config(MIGRATE_BUNDLE, Map.of()));
    assertTrue(bad.contains("quarkus.mailer.username"), bad.toString());
    assertTrue(bad.contains("quarkus.mailer.password"), bad.toString());
  }

  @Test
  void aJobWithoutTheDdlPairFailsToConfigureInsteadOfMigratingAsNobody() throws IOException {
    // The empty default on the Flyway properties is for the SERVICE. The job also reads DB_* for the
    // datasource, which has no default, so a job whose file lost the pair stops before it connects.
    String without = MIGRATE_BUNDLE.replaceAll("(?m)^DB_(USERNAME|PASSWORD)=.*\n", "");
    List<String> bad = unresolved(config(without, jobEnvironment()));
    assertTrue(bad.contains("quarkus.datasource.username"), bad.toString());
    assertTrue(bad.contains("quarkus.datasource.password"), bad.toString());
  }

  @Test
  void aJobGivenTheServicesFileWouldServeAsTheRuntimeRoleAndMigrateAsNobody() throws IOException {
    // What the deploy and verify:deploy refuse by name: the job mounting the service's secret. Its
    // datasource would open as zen_runtime, which has no DDL rights, and Flyway would be given a name
    // that is no role.
    SmallRyeConfig config = config(SERVICE_BUNDLE, jobEnvironment());
    assertEquals("zen_runtime.ref", config.getValue("quarkus.datasource.username", String.class));
    assertEquals("no-ddl-role", config.getValue("quarkus.flyway.username", String.class));
  }

  // ---- precedence, which is why verify:deploy forbids a secret as a variable

  @Test
  void aNonEmptyEnvironmentVariableBeatsTheFile() throws IOException {
    SmallRyeConfig config =
        config(SERVICE_BUNDLE, Map.of("APP_DB_USERNAME", "from-env", "DB_USERNAME", "ddl-from-env"));
    assertEquals("from-env", config.getValue("quarkus.datasource.username", String.class));
    // A DDL name set as a variable of the service is what puts the DDL role back in reach of its
    // Flyway properties, which is why verify:deploy fails on one.
    assertEquals("ddl-from-env", config.getValue("quarkus.flyway.username", String.class));
  }
}

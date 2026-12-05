package prudent;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.smallrye.config.EnvConfigSource;
import io.smallrye.config.PropertiesConfigSource;
import io.smallrye.config.SmallRyeConfig;
import io.smallrye.config.SmallRyeConfigBuilder;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Proves how the secrets bundle (ADR-154) reaches Prudent's configuration, against Prudent's own
 * {@code application.properties} read from {@code src/main/resources} with the {@code prod} profile
 * active.
 *
 * <p>The deploy mounts one Secret Manager secret as {@code /work/config/application.properties}.
 * Quarkus loads that file at ordinal 260, above the jar's own {@code application.properties} (250)
 * and below environment variables (300), and every {@code ${DB_PASSWORD}}-style reference resolves
 * against it. Three claims rest on that, and a wrong one fails silently:
 *
 * <ul>
 *   <li><strong>the migration job must not serve as {@code APP_DB_*}.</strong> The job shares the
 *       file, which holds the least-privilege role's name and password, and {@code
 *       %prod.quarkus.datasource.username} is {@code ${APP_DB_USERNAME:${DB_USERNAME}}}. Empty
 *       environment overrides would NOT put it back on {@code DB_*}: SmallRye does not fall back on
 *       an empty expansion. Overrides that reference {@code ${DB_USERNAME}} and {@code
 *       ${DB_PASSWORD}} do, and those are read here from the deploy task's own text, so the test
 *       cannot drift from what is deployed;
 *   <li>Flyway connects as {@code DB_USERNAME} whatever {@code APP_DB_*} says;
 *   <li>every secret reaches the property that uses it, and a key missing from the file leaves a
 *       default empty without a word, which is why the deploy reads the bundle before it does
 *       anything.
 * </ul>
 *
 * <p>No Quarkus boot is needed, and none would show this: the question is how SmallRye resolves the
 * names, and a {@code @QuarkusTest} runs in the {@code test} profile, where these lines are not even
 * selected.
 */
class SecretBundleConfigTest {

  /**
   * What the bundle holds, as jZen's {@code zen-secrets.py} writes it: {@code
   * src/test/resources/secret-bundle.properties} is that script's own {@code render} output, and
   * {@code scripts/test_secret_bundle.py} fails when it stops being so. The awkward values are on
   * purpose: a backslash, a {@code #} and {@code =} inside a value, a leading space, a {@code $}.
   */
  private static final String BUNDLE = read(resolve("src/test/resources/secret-bundle.properties"));

  private static final Path APPLICATION_PROPERTIES = resolve("src/main/resources/application.properties");
  private static final Path TASKFILE = resolve("../Taskfile.yml");

  /**
   * A path under this module, from Maven's {@code basedir} rather than the working directory, so the
   * test does not depend on where the JVM was started. The Taskfile is the module's sibling in the
   * repository, which is a fact of the layout and not of the invocation.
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
    return new SmallRyeConfigBuilder()
        .addDefaultInterceptors()
        .withProfile("prod")
        .withSources(new PropertiesConfigSource(APPLICATION_PROPERTIES.toUri().toURL(), 250))
        .withSources(new PropertiesConfigSource(file.toUri().toURL(), 260))
        .withSources(new EnvConfigSource(env, 300))
        .build();
  }

  /**
   * The two environment variables {@code deploy:cloudrun} gives the migration job, read from the
   * Taskfile: the single-quoted {@code JOB_DDL_ROLE_*='NAME=VALUE'} assignments.
   */
  private static Map<String, String> jobEnvironment() throws IOException {
    assertTrue(Files.isRegularFile(TASKFILE), TASKFILE.toAbsolutePath() + " is not where the test expects it");
    Matcher m =
        Pattern.compile("^\\s*JOB_DDL_ROLE_\\w+='([A-Z_]+)=([^']*)'\\s*$", Pattern.MULTILINE)
            .matcher(Files.readString(TASKFILE, StandardCharsets.UTF_8));
    Map<String, String> env = new HashMap<>();
    while (m.find()) {
      env.put(m.group(1), m.group(2));
    }
    assertEquals(
        java.util.Set.of("APP_DB_USERNAME", "APP_DB_PASSWORD"),
        env.keySet(),
        "deploy:cloudrun must give the migration job exactly APP_DB_USERNAME and APP_DB_PASSWORD");
    return env;
  }

  @Test
  void theBundleFileSuppliesEverySecretWithTheScriptsEscaping() throws IOException {
    SmallRyeConfig config = config(BUNDLE, Map.of());
    assertEquals("ddl\\pass=word # not a comment", config.getValue("DB_PASSWORD", String.class));
    assertEquals(" runtime$pass", config.getValue("APP_DB_PASSWORD", String.class));
    assertEquals("tok+en/==", config.getValue("ZEN_JOBS_TRIGGER_TOKEN", String.class));
  }

  @Test
  void eachSecretReachesThePropertyThatUsesIt() throws IOException {
    SmallRyeConfig config = config(BUNDLE, Map.of());
    assertEquals("sb_secret_abc", config.getValue("prudent.supabase.secret-key", String.class));
    assertEquals("tok+en/==", config.getValue("zen.jobs.trigger.token", String.class));
    assertEquals("smtp-user", config.getValue("quarkus.mailer.username", String.class));
    assertEquals("smtp-pass", config.getValue("quarkus.mailer.password", String.class));
    assertEquals(
        "jdbc:postgresql://pooler:5432/postgres",
        config.getValue("quarkus.datasource.jdbc.url", String.class));
    assertEquals(
        "jdbc:postgresql://pooler:5432/postgres",
        config.getValue("quarkus.flyway.jdbc-url", String.class));
  }

  @Test
  void aKeyMissingFromTheFileLeavesTheAdminKeyAndTheJobsTokenEmptyWithoutAFailure()
      throws IOException {
    // The reason the deploy reads the bundle before it does anything (ADR-154): a per-key
    // --set-secrets refused a missing secret, and a file does not. These two have an empty default,
    // so the application boots; admin calls then fail, and the jobs endpoint rejects every tick.
    String without =
        BUNDLE.replace("SUPABASE_SECRET_KEY=sb_secret_abc\n", "")
            .replace("ZEN_JOBS_TRIGGER_TOKEN=tok+en/==\n", "");
    SmallRyeConfig config = config(without, Map.of());
    assertEquals("", config.getConfigValue("prudent.supabase.secret-key").getValue());
    assertEquals("", config.getConfigValue("zen.jobs.trigger.token").getValue());
  }

  @Test
  void theServiceServesAsTheLeastPrivilegeRoleWhenTheBundleHoldsIt() throws IOException {
    SmallRyeConfig config = config(BUNDLE, Map.of());
    assertEquals("zen_runtime.ref", config.getValue("quarkus.datasource.username", String.class));
    assertEquals(" runtime$pass", config.getValue("quarkus.datasource.password", String.class));
  }

  @Test
  void anEmptyOverrideDoesNotFallBackWhichIsWhyTheJobReferencesDbInstead() throws IOException {
    // The design the issue first proposed (APP_DB_USERNAME= and APP_DB_PASSWORD= on the job) would
    // not hold. SmallRye treats an empty value as missing when a property is READ, but not when
    // ${A:default} is EXPANDED: an empty A wins and the default is never consulted. The job's
    // datasource would be configured with no role at all, not with DB_*.
    SmallRyeConfig config = config(BUNDLE, Map.of("APP_DB_USERNAME", "", "APP_DB_PASSWORD", ""));
    assertEquals("", config.getConfigValue("quarkus.datasource.username").getValue());
    assertEquals("", config.getConfigValue("quarkus.datasource.password").getValue());
  }

  @Test
  void theMigrationJobKeepsTheDdlRoleEvenThoughTheBundleHoldsAppDb() throws IOException {
    // The guarded behaviour, with the environment taken from the deploy task's own text: the job
    // is given APP_DB_USERNAME=${DB_USERNAME} and APP_DB_PASSWORD=${DB_PASSWORD}, which expand
    // against the file, so the role is the DDL one whatever the file holds for APP_DB_*.
    SmallRyeConfig config = config(BUNDLE, jobEnvironment());
    assertEquals("postgres.ref", config.getValue("quarkus.datasource.username", String.class));
    assertEquals(
        "ddl\\pass=word # not a comment",
        config.getValue("quarkus.datasource.password", String.class));
  }

  @Test
  void flywayConnectsAsTheDdlRoleWhateverAppDbSays() throws IOException {
    for (Map<String, String> env : java.util.List.of(Map.<String, String>of(), jobEnvironment())) {
      SmallRyeConfig config = config(BUNDLE, env);
      assertEquals("postgres.ref", config.getValue("quarkus.flyway.username", String.class));
      assertEquals(
          "ddl\\pass=word # not a comment", config.getValue("quarkus.flyway.password", String.class));
    }
  }

  @Test
  void aNonEmptyEnvironmentVariableBeatsTheFile() throws IOException {
    SmallRyeConfig config =
        config(BUNDLE, Map.of("APP_DB_USERNAME", "from-env", "DB_USERNAME", "ddl-from-env"));
    assertEquals("from-env", config.getValue("quarkus.datasource.username", String.class));
    assertEquals("ddl-from-env", config.getValue("quarkus.flyway.username", String.class));
  }
}

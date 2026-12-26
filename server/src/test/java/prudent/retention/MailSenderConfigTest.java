package prudent.retention;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.smallrye.config.EnvConfigSource;
import io.smallrye.config.PropertiesConfigSource;
import io.smallrye.config.SmallRyeConfig;
import io.smallrye.config.SmallRyeConfigBuilder;
import java.io.IOException;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.Test;

/**
 * The sender of the service's mail in the profile a deploy runs (ADR-193). {@code %prod} states
 * {@code quarkus.mailer.from} on its own, so the {@code %test} value the mail tests see says nothing
 * about it: this reads {@code application.properties} from {@code src/main/resources} with the
 * {@code prod} profile active, and hands what it composes to {@link MailSenderCheck}.
 */
class MailSenderConfigTest {

  private static SmallRyeConfig prod(Map<String, String> env) throws IOException {
    Path file =
        Path.of(System.getProperty("basedir", "."))
            .resolve("src/main/resources/application.properties");
    return new SmallRyeConfigBuilder()
        .addDefaultInterceptors()
        .withProfile("prod")
        .withSources(new PropertiesConfigSource(file.toUri().toURL(), 250))
        .withSources(new EnvConfigSource(env, 300))
        .build();
  }

  @Test
  void theDeployedSenderIsPrudentAtTheConfiguredAddress() throws IOException {
    assertEquals(
        "Prudent <noreply@example.org>",
        prod(Map.of("SMTP_FROM", "noreply@example.org"))
            .getValue("quarkus.mailer.from", String.class));
  }

  @Test
  void anUnsetSenderAddressLeavesNoSenderAndNotANameWithoutAnAddress() throws IOException {
    // Read the way Quarkus reads it: its mailer takes `from` as optional, so the property alone
    // does not stop the boot. MailSenderCheck does.
    assertEquals(
        Optional.empty(), prod(Map.of()).getOptionalValue("quarkus.mailer.from", String.class));
  }

  /** The check as a serving process or the migration job runs it, on what {@code %prod} composes. */
  private static MailSenderCheck check(Map<String, String> env, boolean migrateOnly)
      throws IOException {
    MailSenderCheck check = new MailSenderCheck();
    check.from = prod(env).getOptionalValue("quarkus.mailer.from", String.class);
    check.migrateOnly = migrateOnly;
    return check;
  }

  @Test
  void aServingProcessWithASenderAddressStarts() throws IOException {
    MailSenderCheck check = check(Map.of("SMTP_FROM", "noreply@example.org"), false);
    assertDoesNotThrow(() -> check.check(null));
  }

  @Test
  void aServingProcessWithoutASenderAddressRefusesToStart() throws IOException {
    for (Map<String, String> env :
        List.of(
            Map.<String, String>of(),
            Map.of("SMTP_FROM", ""),
            Map.of("SMTP_FROM", "   "),
            Map.of("SMTP_FROM", "foo"),
            Map.of("SMTP_FROM", "Bank <a@example.org>"))) {
      MailSenderCheck check = check(env, false);
      IllegalStateException e =
          assertThrows(IllegalStateException.class, () -> check.check(null), env.toString());
      assertTrue(e.getMessage().contains("SMTP_FROM"), e.getMessage());
    }
  }

  @Test
  void theMigrationJobSendsNoMailAndIsNotHeldToIt() throws IOException {
    MailSenderCheck check = check(Map.of("SMTP_FROM", ""), true);
    assertDoesNotThrow(() -> check.check(null));
  }
}

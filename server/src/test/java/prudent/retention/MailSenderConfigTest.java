package prudent.retention;

import static org.junit.jupiter.api.Assertions.assertEquals;

import io.smallrye.config.EnvConfigSource;
import io.smallrye.config.PropertiesConfigSource;
import io.smallrye.config.SmallRyeConfig;
import io.smallrye.config.SmallRyeConfigBuilder;
import java.io.IOException;
import java.nio.file.Path;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.Test;

/**
 * The sender of the service's mail in the profile a deploy runs (ADR-193). {@code %prod} states
 * {@code quarkus.mailer.from} on its own, so the {@code %test} value the mail tests see says nothing
 * about it: this reads {@code application.properties} from {@code src/main/resources} with the
 * {@code prod} profile active.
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
    // Read the way Quarkus reads it: its mailer takes `from` as optional, so this property does
    // not stop the boot. vert.x refuses a send with no sender, and the warning is not confirmed.
    assertEquals(
        Optional.empty(), prod(Map.of()).getOptionalValue("quarkus.mailer.from", String.class));
  }
}

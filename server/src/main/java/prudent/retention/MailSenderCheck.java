package prudent.retention;

import io.quarkus.runtime.StartupEvent;
import io.vertx.ext.mail.mailencoder.EmailAddress;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.enterprise.event.Observes;
import java.util.Optional;
import org.eclipse.microprofile.config.inject.ConfigProperty;

/**
 * Refuses to start a serving process whose mail sender has no address (ADR-193).
 *
 * <p>The configuration writes the name around {@code SMTP_FROM}, so an empty {@code SMTP_FROM} does
 * not leave the sender unset: it makes {@code Prudent <>}. vert.x accepts that and would give the
 * relay an empty envelope sender, and a relay that took the message would have {@link
 * DormancyWarningMailer} confirm a warning that came from nobody, which moves an account toward
 * erasure. An unset {@code SMTP_FROM} is refused here too: it would boot, and then no warning could
 * ever be sent.
 *
 * <p>The migration job ({@code zen.migrate-only}) sends no mail and is exempt. {@code %dev} and
 * {@code %test} carry a placeholder address, so they pass without a switch of their own.
 */
@ApplicationScoped
public class MailSenderCheck {

  private static final String REFUSAL =
      "SMTP_FROM must be one plain address, local@host: the mail sender has none, or it cannot be read"
          + " (ADR-193).";

  @ConfigProperty(name = "quarkus.mailer.from")
  Optional<String> from;

  @ConfigProperty(name = "zen.migrate-only", defaultValue = "false")
  boolean migrateOnly;

  void check(@Observes StartupEvent event) {
    if (migrateOnly) {
      return;
    }
    // Parsed by the class that writes the envelope sender, so this judges what would be sent.
    String address;
    try {
      address = from.map(value -> new EmailAddress(value).getEmail()).orElse("");
    } catch (IllegalArgumentException e) {
      // A blank or malformed SMTP_FROM lands here. vert.x's message does not name the variable.
      throw new IllegalStateException(REFUSAL, e);
    }
    if (address.isBlank()) {
      throw new IllegalStateException(REFUSAL);
    }
  }
}

package prudent.auth;

import static io.restassured.RestAssured.given;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.QuarkusTestProfile;
import io.quarkus.test.junit.TestProfile;
import io.restassured.response.Response;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * The route the sign-up and recovery mail links to (ADR-170, jlogicsoftware/prudent#188): Prudent's
 * assembled server answers {@code GET /auth/confirm}, which is jZen's {@code AuthConfirmResource}
 * (jZenDev/jZen#154), not a 404 and not the web shell.
 *
 * <p>This is the half of the deploy-ordering rule that a suite can prove: a mail whose link points
 * here is a dead link on a server that lacks the route, and nothing else in the suite would notice,
 * because the route has no client of its own in Prudent. {@code scripts/hosted_mail_templates.py}
 * repeats the same probe against the live origin before it writes a template.
 *
 * <p>The profile registers Prudent's own native return address, as the deployed service does through
 * {@code AUTH_REDIRECT_URIS}; the deployed value is checked by {@code task verify:deploy}.
 */
@QuarkusTest
@TestProfile(AuthConfirmRouteTest.NativeReturn.class)
class AuthConfirmRouteTest {

  private static final String NATIVE = "prudent://auth-callback";

  public static class NativeReturn implements QuarkusTestProfile {
    @Override
    public Map<String, String> getConfigOverrides() {
      return Map.of("auth.redirect-uris", NATIVE);
    }
  }

  @Test
  void aSignupLinkLandsOnAPageWhoseContinueOpensTheApp() {
    Response response = landing("signup", NATIVE);

    assertEquals(200, response.statusCode());
    assertTrue(response.contentType().startsWith("text/html"), response.contentType());
    String body = response.getBody().asString();
    assertTrue(
        body.contains("href=\"prudent://auth-callback?token_hash=probe&amp;type=signup\""), body);
    assertFalse(body.contains("supabase.co"), "the page must not name the provider host");
  }

  @Test
  void aRecoveryLinkCarriesItsTypeToTheApp() {
    String body = landing("recovery", NATIVE).getBody().asString();

    assertTrue(
        body.contains("href=\"prudent://auth-callback?token_hash=probe&amp;type=recovery\""), body);
  }

  @Test
  void theLandingSpendsNothingAndLeaksNoReferrer() {
    Response response = landing("signup", NATIVE);

    assertEquals("no-referrer", response.getHeader("Referrer-Policy"));
    assertEquals("no-store", response.getHeader("Cache-Control"));
  }

  @Test
  void aReturnAddressOutsideTheAllowlistIsRefusedAndNotEchoed() {
    Response response = landing("signup", "https://elsewhere.example/steal");

    assertEquals(400, response.statusCode());
    assertFalse(response.getBody().asString().contains("elsewhere.example"));
  }

  @Test
  void aLinkWithoutAHashIsIncompleteNotMissing() {
    int status = given().redirects().follow(false).get("/auth/confirm").statusCode();

    assertEquals(400, status, "a 404 here would mean the route is not deployed");
  }

  @Test
  void thePageSaysItIsPrudents() {
    String body = landing("signup", NATIVE).getBody().asString();

    assertTrue(body.contains("<p class=\"app\">Prudent</p>"), body);
    assertTrue(body.contains("<img src=\"/icons/Icon-192.png\""), body);
    assertTrue(body.contains(".continue{background:#2e7d32;"), body);
    // The server serves the web bundle's copy, which a test run does not build. The source it is
    // built from is what a rename would move.
    assertTrue(Files.exists(Path.of("../client/web/icons/Icon-192.png")), "the logo has no source");
  }

  @Test
  void aPolishReaderGetsPolishWhichPrudentSupplies() {
    String body = landingIn("pl-PL,pl;q=0.9,en;q=0.8");

    assertTrue(body.contains("<html lang=\"pl\">"), body);
    assertTrue(body.contains("Przejdź dalej, aby dokończyć logowanie."), body);
    assertTrue(body.contains(">Dalej</a>"), body);
  }

  @Test
  void aUkrainianReaderGetsTheFrameworksUkrainian() {
    assertTrue(landingIn("uk").contains("<html lang=\"uk\">"));
  }

  private static String landingIn(String acceptLanguage) {
    return given()
        .redirects()
        .follow(false)
        .header("Accept-Language", acceptLanguage)
        .queryParam("token_hash", "probe")
        .queryParam("type", "recovery")
        .queryParam("next", NATIVE)
        .get("/auth/confirm")
        .andReturn()
        .getBody()
        .asString();
  }

  private static Response landing(String type, String next) {
    return given()
        .redirects()
        .follow(false)
        .queryParam("token_hash", "probe")
        .queryParam("type", type)
        .queryParam("next", next)
        .get("/auth/confirm")
        .andReturn();
  }
}

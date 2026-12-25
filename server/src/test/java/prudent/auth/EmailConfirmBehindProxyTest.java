package prudent.auth;

import static io.restassured.RestAssured.given;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.QuarkusTestProfile;
import io.quarkus.test.junit.TestProfile;
import io.restassured.response.Response;
import java.io.IOException;
import java.io.Reader;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.Map;
import java.util.Properties;
import org.junit.jupiter.api.Test;

/**
 * A browser can finish an email link on the deployed service (ADR-188).
 *
 * <p>Cloud Run ends TLS in front of the server, so the server is spoken to over plain HTTP and only
 * {@code X-Forwarded-Proto} says the browser used {@code https}. jZen's {@code POST
 * /api/v1/auth/confirm} is refused unless the browser's {@code Origin} equals the address the server
 * believes it was asked on, so without the {@code %prod} proxy settings every sign-up and recovery
 * link failed in every browser. A native client sends no {@code Origin} and never showed it.
 *
 * <p>The profile takes the proxy settings from the {@code %prod} lines of {@code
 * application.properties} itself, so removing them there fails this class. {@code allow-x-forwarded}
 * alone is not held: Quarkus reads these headers without it once forwarding is on.
 */
@QuarkusTest
@TestProfile(EmailConfirmBehindProxyTest.DeployedProxySettings.class)
class EmailConfirmBehindProxyTest {

  private static final String HOST = "prudent.example.test";

  public static class DeployedProxySettings implements QuarkusTestProfile {
    @Override
    public Map<String, String> getConfigOverrides() {
      Properties deployed = new Properties();
      try (Reader reader =
          Files.newBufferedReader(
              Path.of("src/main/resources/application.properties"), StandardCharsets.UTF_8)) {
        deployed.load(reader);
      } catch (IOException e) {
        throw new UncheckedIOException(e);
      }
      Map<String, String> overrides = new HashMap<>();
      for (String name : deployed.stringPropertyNames()) {
        if (name.startsWith("%prod.quarkus.http.proxy.")
            || name.equals("%prod.zen.ratelimit.forwarded-hops")) {
          overrides.put(name.substring("%prod.".length()), deployed.getProperty(name));
        }
      }
      return overrides;
    }
  }

  @Test
  void aBrowserOnTheServicesOwnOriginIsNotRefused() {
    Response response = confirm("https://" + HOST);

    assertNotEquals(403, response.statusCode(), response.asString());
    assertNotEquals(429, response.statusCode(), response.asString());
  }

  /** An origin CORS lets through, so that what refuses it is the confirmation's own rule. */
  @Test
  void anotherOriginIsStillRefused() {
    Response response = confirm("http://localhost:8090");

    assertEquals(403, response.statusCode(), response.asString());
    assertEquals("csrf_failed", response.jsonPath().getString("code"));
  }

  @Test
  void theSameHostOverPlainHttpIsStillRefused() {
    Response response = confirm("http://" + HOST);

    assertEquals(403, response.statusCode(), response.asString());
  }

  @Test
  void transportSecurityIsSentOnlyWhenTheClientUsedTls() {
    assertNotNull(health("https").getHeader("Strict-Transport-Security"));
    assertNull(health("http").getHeader("Strict-Transport-Security"));
  }

  private static Response confirm(String origin) {
    return given()
        .header("Host", HOST)
        .header("X-Forwarded-Proto", "https")
        .header("X-Forwarded-For", "203.0.113.7")
        .header("Origin", origin)
        .header("Sec-Fetch-Site", "same-origin")
        .header("X-Zen-Transport", "json")
        .contentType("application/json")
        .body("{\"tokenHash\":\"not-a-real-token\",\"type\":\"signup\"}")
        .post("/api/v1/auth/confirm")
        .andReturn();
  }

  private static Response health(String proto) {
    return given()
        .header("X-Forwarded-Proto", proto)
        .header("X-Forwarded-For", "203.0.113.8")
        .header("X-Zen-Transport", "json")
        .get("/api/v1/health")
        .andReturn();
  }
}

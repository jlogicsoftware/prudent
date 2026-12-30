package prudent;

import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import org.flywaydb.core.Flyway;
import org.flywaydb.core.api.MigrationInfo;
import org.flywaydb.core.api.MigrationVersion;

/**
 * A database of its own in the test Postgres, stopped at an old schema version and holding the
 * synthetic data of {@code src/test/resources/migration}.
 *
 * <p><strong>Why an old version is built from a directory and not with a Flyway target.</strong>
 * Flyway runs repeatable migrations under a target too, and today's {@code
 * R__prudent_row_level_security} names tables that an old schema does not have, so it fails there.
 * The old database had that file as it was then. {@link #migrateTo} therefore gives Flyway the
 * versioned files up to the version, and the repeatable with the missing tables skipped; its
 * checksum differs from today's, so {@link #migrateToLatest} runs it again, as a deploy did.
 *
 * <p><strong>What is not of that time.</strong> The other repeatables, jZen's, are today's: an old
 * version here is the old tables under today's roles and grants. Everything also connects as the
 * owner of the tables, whom row-level security does not hold, so a lost policy or grant is not
 * noticed; {@code PrudentRowLevelSecurityTest} is about those. Lost constraints and triggers are not
 * noticed either: only columns, rows and balances are compared.
 */
final class PocDatabase {

  /** The first Prudent schema. */
  static final String FIRST_SCHEMA = "20260817090000";

  /** The newest migration in git when the persistent environment was created, on 2026-10-22. */
  static final String OCTOBER_SCHEMA = "20261009090000";

  /** The newest migration when the third starting point was added, on 2026-12-29. */
  static final String DECEMBER_SCHEMA = "20261208091932";

  private static final String LOCATION = "db/migration";

  private static final String POLICIES = "R__prudent_row_level_security.sql";

  private final String url;
  private final String username;
  private final String password;

  private PocDatabase(String url, String username, String password) {
    this.url = url;
    this.username = username;
    this.password = password;
  }

  /** Creates the empty database {@code name} in the server that {@code serverUrl} points at. */
  static PocDatabase create(String serverUrl, String username, String password, String name)
      throws SQLException {
    drop(serverUrl, username, password, name);
    try (Connection server = DriverManager.getConnection(serverUrl, username, password);
        Statement statement = server.createStatement()) {
      statement.execute("CREATE DATABASE " + name);
    }
    return new PocDatabase(
        serverUrl.replaceFirst("(//[^/]+/)[^?]+", "$1" + name), username, password);
  }

  static void drop(String serverUrl, String username, String password, String name)
      throws SQLException {
    try (Connection server = DriverManager.getConnection(serverUrl, username, password);
        Statement statement = server.createStatement()) {
      statement.execute("DROP DATABASE IF EXISTS " + name + " WITH (FORCE)");
    }
  }

  String url() {
    return url;
  }

  /** Every versioned migration on the classpath after {@code version}, oldest first. */
  List<String> versionsAfter(String version) {
    MigrationVersion start = MigrationVersion.fromVersion(version);
    return Arrays.stream(migrations())
        .filter(m -> m.isVersioned() && m.getVersion().compareTo(start) > 0)
        .map(m -> m.getVersion().getVersion())
        .toList();
  }

  /** Brings the schema to {@code version}, with the migration files a build of that time carried. */
  void migrateTo(String version) throws IOException, SQLException {
    MigrationVersion last = MigrationVersion.fromVersion(version);
    Path directory = Files.createTempDirectory("prudent-migrations-");
    try {
      for (MigrationInfo migration : migrations()) {
        if (migration.isVersioned() && migration.getVersion().compareTo(last) > 0) {
          continue;
        }
        String sql = resource(LOCATION + "/" + migration.getScript());
        if (migration.getScript().equals(POLICIES)) {
          sql = skippingTablesThatDoNotExist(sql);
        }
        Files.writeString(directory.resolve(migration.getScript()), sql);
      }
      flyway("filesystem:" + directory).migrate();
      List<List<String>> reached =
          query(
              "SELECT version FROM flyway_schema_history WHERE version IS NOT NULL AND success"
                  + " ORDER BY installed_rank DESC LIMIT 1");
      if (!reached.equals(List.of(List.of(version)))) {
        throw new IllegalStateException("Asked for version " + version + ", reached " + reached);
      }
    } finally {
      try (var files = Files.list(directory)) {
        for (Path file : files.toList()) {
          Files.delete(file);
        }
      }
      Files.delete(directory);
    }
  }

  /** What a deploy runs: every migration of this build that the database does not have. */
  void migrateToLatest() {
    flyway(LOCATION).migrate();
  }

  /** Runs one of the data files of {@code src/test/resources/migration}. */
  void load(String file) throws SQLException {
    try (Connection owner = connect();
        Statement statement = owner.createStatement()) {
      statement.execute(resource("migration/" + file));
    }
  }

  /** The columns of every table in the schema, in a stable order. */
  Map<String, List<String>> columns() throws SQLException {
    Map<String, List<String>> columns = new TreeMap<>();
    for (List<String> row :
        query(
            "SELECT c.table_name, c.column_name FROM information_schema.columns c"
                + " JOIN information_schema.tables t USING (table_schema, table_name)"
                + " WHERE c.table_schema = 'public' AND t.table_type = 'BASE TABLE'"
                + " AND c.table_name <> 'flyway_schema_history'"
                + " ORDER BY c.table_name, c.ordinal_position")) {
      columns.computeIfAbsent(row.get(0), table -> new ArrayList<>()).add(row.get(1));
    }
    return columns;
  }

  /** Every row of every table named in {@code columns}, with those columns only, as JSON text. */
  Map<String, List<String>> contents(Map<String, List<String>> columns) throws SQLException {
    Map<String, List<String>> contents = new TreeMap<>();
    for (Map.Entry<String, List<String>> table : columns.entrySet()) {
      contents.put(
          table.getKey(),
          query(
                  "SELECT to_jsonb(kept)::text FROM (SELECT "
                      + String.join(", ", table.getValue())
                      + " FROM "
                      + table.getKey()
                      + ") kept ORDER BY 1")
              .stream()
              .map(row -> row.get(0))
              .toList());
    }
    return contents;
  }

  /** The rows of {@code sql}, each value as text and SQL {@code NULL} as {@code null}. */
  List<List<String>> query(String sql) throws SQLException {
    try (Connection owner = connect();
        Statement statement = owner.createStatement();
        ResultSet rows = statement.executeQuery(sql)) {
      List<List<String>> all = new ArrayList<>();
      while (rows.next()) {
        List<String> row = new ArrayList<>();
        for (int i = 1; i <= rows.getMetaData().getColumnCount(); i++) {
          row.add(rows.getString(i));
        }
        all.add(row);
      }
      return all;
    }
  }

  private Connection connect() throws SQLException {
    return DriverManager.getConnection(url, username, password);
  }

  private MigrationInfo[] migrations() {
    return flyway(LOCATION).info().all();
  }

  private Flyway flyway(String location) {
    return Flyway.configure(Thread.currentThread().getContextClassLoader())
        .dataSource(url, username, password)
        .locations(location)
        .load();
  }

  private static String skippingTablesThatDoNotExist(String policies) {
    String guarded =
        policies.replaceFirst(
            "(?m)^    LOOP$", "    LOOP CONTINUE WHEN to_regclass(target_table) IS NULL;");
    if (guarded.equals(policies)) {
      throw new IllegalStateException(POLICIES + " no longer has the loop this test guards");
    }
    return guarded;
  }

  private static String resource(String name) {
    try (InputStream in =
        Thread.currentThread().getContextClassLoader().getResourceAsStream(name)) {
      if (in == null) {
        throw new IllegalStateException("No such resource: " + name);
      }
      return new String(in.readAllBytes(), StandardCharsets.UTF_8);
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }
}

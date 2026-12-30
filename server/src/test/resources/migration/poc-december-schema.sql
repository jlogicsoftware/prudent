-- Synthetic data added on top of poc-october-schema.sql once the schema is at V20261208091932, the
-- newest migration on 2026-12-29: what the statement import, bank numbers and category kinds write.
-- No value comes from a real person, a real bank account or a real statement.

UPDATE prudent_account SET account_number = 'TESTNUMBER00000001' WHERE id = 'a0000000-0000-4000-8000-000000000003';

INSERT INTO prudent_category (id, user_id, title, icon_key, description, color_argb, kind) VALUES
    ('a1000000-0000-4000-8000-000000000004', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Bills', 'work', '', 4283215696, 1),
    ('a1000000-0000-4000-8000-000000000005', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Wages', 'work', '', 4283215696, 2);

-- Two identical statement rows, told apart by their occurrence, and one other.
INSERT INTO prudent_record
    (id, user_id, title, amount_minor, currency, record_date, category_id, account_id, import_fingerprint, import_occurrence) VALUES
    ('a2000000-0000-4000-8000-00000000000c', 'aaaaaaaa-0000-0000-0000-00000000000a', 'TEST ticket', -1500, 'PLN', '2026-11-20', 'a1000000-0000-4000-8000-000000000004', 'a0000000-0000-4000-8000-000000000003', 'v1:' || repeat('a1', 32), 1),
    ('a2000000-0000-4000-8000-00000000000d', 'aaaaaaaa-0000-0000-0000-00000000000a', 'TEST ticket', -1500, 'PLN', '2026-11-20', 'a1000000-0000-4000-8000-000000000004', 'a0000000-0000-4000-8000-000000000003', 'v1:' || repeat('a1', 32), 2),
    ('a2000000-0000-4000-8000-00000000000e', 'aaaaaaaa-0000-0000-0000-00000000000a', 'TEST wages', 7000, 'PLN', '2026-11-21', 'a1000000-0000-4000-8000-000000000005', 'a0000000-0000-4000-8000-000000000003', 'v1:' || repeat('b2', 32), 1);

-- The session those came from, whose rows are gone, and an open one with a row in each status.
INSERT INTO prudent_import_session
    (id, user_id, format_id, state, account_id, statement_identity, currency, created_at, state_changed_at, expires_at,
     accepted_rows, duplicate_rows, rejected_rows, committed_written, committed_already_imported,
     default_expense_category_id, default_income_category_id) VALUES
    ('aa000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'erste-pl-csv', 'COMMITTED', 'a0000000-0000-4000-8000-000000000003', NULL, 'PLN', '2026-11-22T10:00:00Z', '2026-11-22T10:05:00Z', '2026-11-23T10:00:00Z', 3, 0, 0, 3, 0, NULL, NULL),
    ('aa000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'erste-pl-csv', 'PREVIEWED', 'a0000000-0000-4000-8000-000000000003', repeat('c3', 32), 'PLN', '2026-12-09T10:00:00Z', '2026-12-09T10:01:00Z', '2026-12-10T10:00:00Z', 1, 1, 1, NULL, NULL, 'a1000000-0000-4000-8000-000000000004', 'a1000000-0000-4000-8000-000000000005');
INSERT INTO prudent_import_row
    (id, session_id, user_id, row_number, status, rejection_code, transaction_date, booking_date, amount_minor, description,
     counterparty, counterparty_account, external_id, fingerprint, occurrence, duplicate_code, category_id, note, hint_code, include_duplicate) VALUES
    ('ab000000-0000-4000-8000-000000000001', 'aa000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 1, 'ACCEPTED', NULL, '2026-12-08', '2026-12-09', -250, 'TEST row', 'TEST payee', 'TESTNUMBER00000002', '1', 'v1:' || repeat('d4', 32), 1, NULL, 'a1000000-0000-4000-8000-000000000001', 'TEST note', 'transfer.own_account', false),
    ('ab000000-0000-4000-8000-000000000002', 'aa000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 2, 'DUPLICATE', NULL, '2026-11-20', '2026-11-20', -1500, 'TEST ticket', NULL, NULL, '2', 'v1:' || repeat('a1', 32), 3, 'duplicate.already_imported', NULL, NULL, NULL, true),
    ('ab000000-0000-4000-8000-000000000003', 'aa000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 3, 'REJECTED', 'row.unknown_kind', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, false);

-- Recorded last although its time is the earliest: the order is the database's number, not the time.
INSERT INTO prudent_goal_allocation
    (id, user_id, kind, target_goal_id, currency, amount_minor, note, created_at, created_by) VALUES
    ('a9000000-0000-4000-8000-000000000005', 'aaaaaaaa-0000-0000-0000-00000000000a', 'ALLOCATE', 'a8000000-0000-4000-8000-000000000001', 'PLN', 10, '', '2026-01-01T00:00:00Z', 'aaaaaaaa-0000-0000-0000-00000000000a');

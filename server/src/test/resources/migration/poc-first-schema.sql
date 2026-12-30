-- Synthetic data as the application could hold it on its first schema (V20260817090000), used by
-- PocDataMigrationTest and PocDataReadTest. No value comes from a real person or a real database.
--
-- The rows of one table are deliberately not inserted in the order they are read back in, so an
-- answer in the right order cannot come from where the rows happen to lie.

INSERT INTO users (id, email, display_name, language, created_at) VALUES
    ('aaaaaaaa-0000-0000-0000-00000000000a', 'alice@example.com', 'Alice', 'pl', '2026-08-17T10:00:00Z'),
    ('bbbbbbbb-0000-0000-0000-00000000000b', 'bob@example.com', 'Bob', 'en', '2026-08-17T11:00:00Z');

INSERT INTO prudent_settings (user_id, main_currency) VALUES
    ('aaaaaaaa-0000-0000-0000-00000000000a', 'EUR'),
    ('bbbbbbbb-0000-0000-0000-00000000000b', 'PLN');

INSERT INTO prudent_account
    (id, user_id, name, kind, is_default, is_active, include_in_total, include_in_overview) VALUES
    ('a0000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Wallet', 'CASH', true, true, true, true),
    ('a0000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Żółta karta', 'CARD', false, false, false, true),
    ('b0000000-0000-4000-8000-000000000001', 'bbbbbbbb-0000-0000-0000-00000000000b', 'Current', 'CHECKING', true, true, true, false);

-- amount_minor is the OPENING amount (ADR-014). One is negative and one is zero.
INSERT INTO prudent_account_balance (account_id, currency, amount_minor, position) VALUES
    ('a0000000-0000-4000-8000-000000000001', 'USD', 0, 2),
    ('a0000000-0000-4000-8000-000000000001', 'EUR', -1250, 0),
    ('a0000000-0000-4000-8000-000000000001', 'PLN', 1000000, 1),
    ('a0000000-0000-4000-8000-000000000002', 'PLN', 0, 0),
    ('b0000000-0000-4000-8000-000000000001', 'EUR', 1, 1),
    ('b0000000-0000-4000-8000-000000000001', 'PLN', 5000, 0);

INSERT INTO prudent_category (id, user_id, title, icon_key, description, color_argb) VALUES
    ('a1000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Food', 'food', 'Groceries', 4283215696),
    ('a1000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Work', 'work', '', 4278190080),
    ('b1000000-0000-4000-8000-000000000001', 'bbbbbbbb-0000-0000-0000-00000000000b', 'Food', 'restaurant', '', 4294967295);

-- 9007199254740993 is the first whole number a double cannot hold.
INSERT INTO prudent_record
    (id, user_id, title, amount_minor, currency, record_date, category_id, account_id) VALUES
    ('a2000000-0000-4000-8000-000000000003', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Coffee', -1, 'EUR', '2026-08-18', 'a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001'),
    ('a2000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Groceries', -12345, 'PLN', '2026-08-17', 'a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001'),
    ('a2000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Salary', 500000, 'PLN', '2026-08-18', 'a1000000-0000-4000-8000-000000000002', 'a0000000-0000-4000-8000-000000000001'),
    ('a2000000-0000-4000-8000-000000000004', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Large', 9007199254740993, 'PLN', '2026-08-19', 'a1000000-0000-4000-8000-000000000002', 'a0000000-0000-4000-8000-000000000002'),
    ('a2000000-0000-4000-8000-000000000005', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Fee', -7, 'PLN', '2026-08-31', 'a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000002'),
    ('b2000000-0000-4000-8000-000000000001', 'bbbbbbbb-0000-0000-0000-00000000000b', 'Lunch', -5001, 'PLN', '2026-08-18', 'b1000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001');

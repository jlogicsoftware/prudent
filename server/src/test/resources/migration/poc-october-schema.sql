-- Synthetic data added on top of poc-first-schema.sql once the schema is at V20261009090000, the
-- newest migration when the persistent environment was created (2026-10-22): what the features built
-- between the two write. No value comes from a real person or a real database.

INSERT INTO prudent_account
    (id, user_id, name, kind, is_default, is_active, include_in_total, include_in_overview, eligible_for_goals) VALUES
    ('a0000000-0000-4000-8000-000000000003', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Savings', 'SAVINGS', false, true, true, true, true);
INSERT INTO prudent_account_balance (account_id, currency, amount_minor, position) VALUES
    ('a0000000-0000-4000-8000-000000000003', 'PLN', 250000, 0),
    ('a0000000-0000-4000-8000-000000000003', 'EUR', 40000, 1);
UPDATE prudent_account SET eligible_for_goals = true WHERE id = 'b0000000-0000-4000-8000-000000000001';

INSERT INTO prudent_category (id, user_id, title, icon_key, description, color_argb, archived_at) VALUES
    ('a1000000-0000-4000-8000-000000000003', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Cinema', 'leisure', '', 4283215696, '2026-10-05T08:00:00.123456Z');

-- A monthly plan of three dates, one in each state, with its reminder on; and a single planned income.
INSERT INTO prudent_plan
    (id, user_id, title, amount_minor, currency, account_id, category_id, payee, note, frequency,
     recurrence_interval, start_date, time_zone, occurrence_count, reminder_enabled, reminder_lead_days) VALUES
    ('a3000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Meal kit', -4000, 'PLN', 'a0000000-0000-4000-8000-000000000001', 'a1000000-0000-4000-8000-000000000001', 'Kitchen', 'Three boxes', 'MONTHLY', 1, '2026-09-05', 'Europe/Warsaw', 3, true, 3);
INSERT INTO prudent_plan
    (id, user_id, title, amount_minor, currency, account_id, category_id, frequency,
     recurrence_interval, start_date, time_zone) VALUES
    ('a3000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Refund due', 100, 'PLN', 'a0000000-0000-4000-8000-000000000001', 'a1000000-0000-4000-8000-000000000002', 'ONCE', 1, '2026-10-20', 'Europe/Warsaw');
INSERT INTO prudent_plan_occurrence (id, user_id, plan_id, occurrence_date, state, reminder_read_at) VALUES
    ('a4000000-0000-4000-8000-000000000003', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a3000000-0000-4000-8000-000000000001', '2026-11-05', 'PLANNED', '2026-10-09T06:30:00Z'),
    ('a4000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a3000000-0000-4000-8000-000000000001', '2026-09-05', 'COMPLETED', NULL),
    ('a4000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a3000000-0000-4000-8000-000000000001', '2026-10-05', 'SKIPPED', NULL),
    ('a4000000-0000-4000-8000-000000000004', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a3000000-0000-4000-8000-000000000002', '2026-10-20', 'PLANNED', NULL);

-- An expense with a payee and a note, a refund, the record that confirmed the first planned date,
-- both legs of a transfer, and a balance correction.
INSERT INTO prudent_record
    (id, user_id, title, amount_minor, currency, record_date, category_id, account_id, payee, note) VALUES
    ('a2000000-0000-4000-8000-000000000006', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Market', -3210, 'PLN', '2026-10-07', 'a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'Stall 4', E'line one\nline two'),
    ('a2000000-0000-4000-8000-000000000007', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Returned', 1000, 'PLN', '2026-09-20', 'a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', '', NULL);
INSERT INTO prudent_record
    (id, user_id, title, amount_minor, currency, record_date, category_id, account_id, plan_id, plan_occurrence_id) VALUES
    ('a2000000-0000-4000-8000-000000000008', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Meal kit', -4100, 'PLN', '2026-09-06', 'a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'a3000000-0000-4000-8000-000000000001', 'a4000000-0000-4000-8000-000000000001');
INSERT INTO prudent_record
    (id, user_id, title, amount_minor, currency, record_date, category_id, account_id, transfer_id, is_correction) VALUES
    ('a2000000-0000-4000-8000-000000000009', 'aaaaaaaa-0000-0000-0000-00000000000a', 'To savings', -20000, 'PLN', '2026-09-30', NULL, 'a0000000-0000-4000-8000-000000000001', 'a5000000-0000-4000-8000-000000000001', false),
    ('a2000000-0000-4000-8000-00000000000a', 'aaaaaaaa-0000-0000-0000-00000000000a', 'To savings', 20000, 'PLN', '2026-09-30', NULL, 'a0000000-0000-4000-8000-000000000003', 'a5000000-0000-4000-8000-000000000001', false),
    ('a2000000-0000-4000-8000-00000000000b', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Correction', 345, 'PLN', '2026-10-01', NULL, 'a0000000-0000-4000-8000-000000000001', NULL, true);

INSERT INTO prudent_budget (id, user_id, category_id, budget_month, currency, amount_minor) VALUES
    ('a6000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a1000000-0000-4000-8000-000000000001', '2026-08-01', 'PLN', 30000),
    ('a6000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a1000000-0000-4000-8000-000000000001', '2026-09-01', 'PLN', 10000),
    ('a6000000-0000-4000-8000-000000000003', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a1000000-0000-4000-8000-000000000001', '2026-10-01', 'PLN', 12000),
    ('a6000000-0000-4000-8000-000000000004', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a1000000-0000-4000-8000-000000000001', '2026-10-01', 'EUR', 5000);
-- August left 30000 - 12345 - 7 = 17648 unspent, which the live reset dropped; the later one was taken back.
INSERT INTO prudent_budget_carry_reset
    (id, user_id, category_id, reset_month, currency, discarded_minor, note, created_at, created_by, revoked_at, revoked_by) VALUES
    ('a7000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a1000000-0000-4000-8000-000000000001', '2026-09-01', 'PLN', 17648, 'Fresh start', '2026-09-02T07:00:00Z', 'aaaaaaaa-0000-0000-0000-00000000000a', NULL, NULL),
    ('a7000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'a1000000-0000-4000-8000-000000000001', '2026-10-01', 'PLN', 6900, '', '2026-10-02T07:00:00Z', 'aaaaaaaa-0000-0000-0000-00000000000a', '2026-10-02T07:05:00Z', 'aaaaaaaa-0000-0000-0000-00000000000a');

INSERT INTO prudent_goal
    (id, user_id, name, currency, target_amount_minor, target_date, status, created_at, status_changed_at) VALUES
    ('a8000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Holiday', 'PLN', 100000, '2027-08-01', 'ACTIVE', '2026-10-05T10:00:00Z', '2026-10-05T10:00:00Z'),
    ('a8000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Bike', 'PLN', 5000, NULL, 'COMPLETED', '2026-10-05T10:01:00Z', '2026-10-08T10:00:00Z'),
    ('a8000000-0000-4000-8000-000000000003', 'aaaaaaaa-0000-0000-0000-00000000000a', 'Dropped', 'PLN', 700, NULL, 'ARCHIVED', '2026-10-05T10:02:00Z', '2026-10-08T10:01:00Z'),
    ('b8000000-0000-4000-8000-000000000001', 'bbbbbbbb-0000-0000-0000-00000000000b', 'Penny', 'EUR', 1, NULL, 'ACTIVE', '2026-10-06T10:00:00Z', '2026-10-06T10:00:00Z');

-- Three entries of one instant, two of Alice's and one of Bob's: the history then read
-- "newest first, one instant by id", so hers is ...04, ...02, ...03, ...01.
INSERT INTO prudent_goal_allocation
    (id, user_id, kind, source_goal_id, target_goal_id, currency, amount_minor, note, created_at, created_by) VALUES
    ('a9000000-0000-4000-8000-000000000003', 'aaaaaaaa-0000-0000-0000-00000000000a', 'ALLOCATE', NULL, 'a8000000-0000-4000-8000-000000000002', 'PLN', 5000, '', '2026-10-07T10:00:00Z', 'aaaaaaaa-0000-0000-0000-00000000000a'),
    ('a9000000-0000-4000-8000-000000000004', 'aaaaaaaa-0000-0000-0000-00000000000a', 'WITHDRAW', 'a8000000-0000-4000-8000-000000000001', NULL, 'PLN', 2500, 'Needed it', '2026-10-08T10:00:00Z', 'aaaaaaaa-0000-0000-0000-00000000000a'),
    ('b9000000-0000-4000-8000-000000000001', 'bbbbbbbb-0000-0000-0000-00000000000b', 'ALLOCATE', NULL, 'b8000000-0000-4000-8000-000000000001', 'EUR', 1, '', '2026-10-07T10:00:00Z', 'bbbbbbbb-0000-0000-0000-00000000000b'),
    ('a9000000-0000-4000-8000-000000000001', 'aaaaaaaa-0000-0000-0000-00000000000a', 'ALLOCATE', NULL, 'a8000000-0000-4000-8000-000000000001', 'PLN', 30000, '', '2026-10-06T10:00:00Z', 'aaaaaaaa-0000-0000-0000-00000000000a'),
    ('a9000000-0000-4000-8000-000000000002', 'aaaaaaaa-0000-0000-0000-00000000000a', 'MOVE', 'a8000000-0000-4000-8000-000000000002', 'a8000000-0000-4000-8000-000000000001', 'PLN', 1000, '', '2026-10-07T10:00:00Z', 'aaaaaaaa-0000-0000-0000-00000000000a');

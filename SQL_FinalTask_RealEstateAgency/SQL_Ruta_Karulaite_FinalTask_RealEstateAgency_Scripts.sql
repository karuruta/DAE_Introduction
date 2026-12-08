-- EPAM Data Engineering Final Task | Rūta Karulaitė | Real Estate Agency
-- Run with psql from the postgres maintenance database as a database/role administrator.
-- Example: psql -X -U postgres -d postgres -f SQL_Ruta_Karulaite_FinalTask_RealEstateAgency_Scripts.sql
\set ON_ERROR_STOP on

-- CREATE DATABASE must run outside a transaction. Serialize concurrent installations.
SELECT pg_advisory_lock(hashtextextended('real_estate_agency.install', 0));
SELECT format('CREATE DATABASE %I', 'real_estate_agency')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'real_estate_agency')
\gexec
\connect real_estate_agency

BEGIN;
SELECT pg_advisory_xact_lock(hashtextextended('real_estate_agency.install', 0));
CREATE SCHEMA IF NOT EXISTS agency;
SET LOCAL search_path = pg_catalog, agency;

-- 1. Parent entities and reference data
CREATE TABLE IF NOT EXISTS agency.neighborhood (
    neighborhood_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    city_name text NOT NULL,
    neighborhood_name text NOT NULL,
    UNIQUE (city_name, neighborhood_name)
);

CREATE TABLE IF NOT EXISTS agency.client (
    client_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    client_code text NOT NULL UNIQUE,
    full_name text NOT NULL,
    email text NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS agency.staff (
    staff_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    staff_code text NOT NULL UNIQUE,
    full_name text NOT NULL,
    work_email text NOT NULL UNIQUE,
    job_title text NOT NULL
);

-- Agent is an optional subtype of staff. Its inherited key identifies the same person.
CREATE TABLE IF NOT EXISTS agency.agent (
    staff_id bigint PRIMARY KEY REFERENCES agency.staff (staff_id),
    license_number text NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS agency.property (
    property_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    cadastral_number text NOT NULL UNIQUE,
    neighborhood_id bigint NOT NULL REFERENCES agency.neighborhood (neighborhood_id),
    street_address text NOT NULL,
    property_type text NOT NULL,
    floor_area_m2 numeric(9,2) NOT NULL,
    room_count smallint NOT NULL
);

-- A client plays the seller/landlord role on a listing and the buyer/tenant role on a deal.
CREATE TABLE IF NOT EXISTS agency.listing (
    listing_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    listing_code text NOT NULL UNIQUE,
    property_id bigint NOT NULL REFERENCES agency.property (property_id),
    owner_client_id bigint NOT NULL REFERENCES agency.client (client_id),
    offer_type text NOT NULL,
    listed_on date NOT NULL DEFAULT CURRENT_DATE,
    withdrawn_on date
);

CREATE TABLE IF NOT EXISTS agency.listing_agent (
    listing_id bigint REFERENCES agency.listing (listing_id),
    agent_id bigint REFERENCES agency.agent (staff_id),
    PRIMARY KEY (listing_id, agent_id)
);

-- Asking prices are historical facts. The latest effective date gives the current price.
CREATE TABLE IF NOT EXISTS agency.listing_price (
    listing_id bigint REFERENCES agency.listing (listing_id),
    effective_on date NOT NULL,
    asking_price_eur numeric(14,2) NOT NULL,
    PRIMARY KEY (listing_id, effective_on)
);

CREATE TABLE IF NOT EXISTS agency.deal (
    deal_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_code text NOT NULL UNIQUE,
    listing_id bigint NOT NULL UNIQUE,
    closing_agent_id bigint NOT NULL,
    counterparty_client_id bigint NOT NULL REFERENCES agency.client (client_id),
    closed_on date NOT NULL DEFAULT CURRENT_DATE,
    agreed_price_eur numeric(14,2) NOT NULL,
    -- The receipt reference is a reversible representation of the unique deal code.
    receipt_reference text GENERATED ALWAYS AS ('RE-' || deal_code) STORED NOT NULL UNIQUE,
    CONSTRAINT fk_deal_assigned_agent FOREIGN KEY (listing_id, closing_agent_id)
        REFERENCES agency.listing_agent (listing_id, agent_id)
);

CREATE TABLE IF NOT EXISTS agency.financial_entry (
    financial_entry_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    entry_code text NOT NULL UNIQUE,
    deal_id bigint REFERENCES agency.deal (deal_id),
    booked_on date NOT NULL DEFAULT CURRENT_DATE,
    entry_type text NOT NULL,
    amount_eur numeric(14,2) NOT NULL
);

CREATE TABLE IF NOT EXISTS agency.market_observation (
    market_observation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    neighborhood_id bigint NOT NULL REFERENCES agency.neighborhood (neighborhood_id),
    month_start date NOT NULL,
    offer_type text NOT NULL,
    source_name text NOT NULL,
    sample_count integer NOT NULL,
    average_asking_eur_per_m2 numeric(12,2) NOT NULL,
    UNIQUE (neighborhood_id, month_start, offer_type, source_name)
);

-- 2. Validation rules
-- PostgreSQL has no ADD CONSTRAINT IF NOT EXISTS. Replacing these named checks
-- in one transaction makes this section rerunnable and revalidates existing rows.
ALTER TABLE agency.property
    DROP CONSTRAINT IF EXISTS ck_property_type,
    DROP CONSTRAINT IF EXISTS ck_property_floor_area,
    DROP CONSTRAINT IF EXISTS ck_property_room_count,
    ADD CONSTRAINT ck_property_type CHECK (property_type IN ('APARTMENT', 'HOUSE')),
    ADD CONSTRAINT ck_property_floor_area CHECK (floor_area_m2 > 0 AND floor_area_m2 <> 'NaN'::numeric),
    ADD CONSTRAINT ck_property_room_count CHECK (room_count > 0);

ALTER TABLE agency.listing
    DROP CONSTRAINT IF EXISTS ck_listing_offer_type,
    DROP CONSTRAINT IF EXISTS ck_listing_date,
    DROP CONSTRAINT IF EXISTS ck_listing_withdrawal,
    ADD CONSTRAINT ck_listing_offer_type CHECK (offer_type IN ('SALE', 'RENT')),
    ADD CONSTRAINT ck_listing_date CHECK (isfinite(listed_on) AND listed_on > DATE '2026-01-01'),
    ADD CONSTRAINT ck_listing_withdrawal CHECK (isfinite(withdrawn_on) AND withdrawn_on >= listed_on);

ALTER TABLE agency.listing_price
    DROP CONSTRAINT IF EXISTS ck_listing_price_positive,
    DROP CONSTRAINT IF EXISTS ck_listing_price_date,
    ADD CONSTRAINT ck_listing_price_positive CHECK (asking_price_eur > 0 AND asking_price_eur <> 'NaN'::numeric),
    ADD CONSTRAINT ck_listing_price_date CHECK (isfinite(effective_on) AND effective_on > DATE '2026-01-01');

ALTER TABLE agency.deal
    DROP CONSTRAINT IF EXISTS ck_deal_date,
    DROP CONSTRAINT IF EXISTS ck_deal_price,
    ADD CONSTRAINT ck_deal_date CHECK (isfinite(closed_on) AND closed_on > DATE '2026-01-01'),
    ADD CONSTRAINT ck_deal_price CHECK (agreed_price_eur > 0 AND agreed_price_eur <> 'NaN'::numeric);

-- Store positive amounts. The entry type determines the sign in financial reporting.
ALTER TABLE agency.financial_entry
    DROP CONSTRAINT IF EXISTS ck_financial_entry_type,
    DROP CONSTRAINT IF EXISTS ck_financial_entry_amount,
    DROP CONSTRAINT IF EXISTS ck_financial_entry_date,
    DROP CONSTRAINT IF EXISTS ck_financial_entry_source,
    ADD CONSTRAINT ck_financial_entry_type CHECK (entry_type IN ('COMMISSION', 'FEE', 'EXPENSE')),
    ADD CONSTRAINT ck_financial_entry_amount CHECK (amount_eur > 0 AND amount_eur <> 'NaN'::numeric),
    ADD CONSTRAINT ck_financial_entry_date CHECK (isfinite(booked_on) AND booked_on > DATE '2026-01-01'),
    ADD CONSTRAINT ck_financial_entry_source CHECK (deal_id IS NOT NULL OR entry_type = 'EXPENSE');

ALTER TABLE agency.market_observation
    DROP CONSTRAINT IF EXISTS ck_market_month_start,
    DROP CONSTRAINT IF EXISTS ck_market_offer_type,
    DROP CONSTRAINT IF EXISTS ck_market_sample_count,
    DROP CONSTRAINT IF EXISTS ck_market_average_price,
    ADD CONSTRAINT ck_market_month_start CHECK (
        isfinite(month_start) AND month_start >= DATE '2026-02-01'
        AND extract(day FROM month_start) = 1
    ),
    ADD CONSTRAINT ck_market_offer_type CHECK (offer_type IN ('SALE', 'RENT')),
    ADD CONSTRAINT ck_market_sample_count CHECK (sample_count > 0),
    ADD CONSTRAINT ck_market_average_price CHECK (
        average_asking_eur_per_m2 > 0 AND average_asking_eur_per_m2 <> 'NaN'::numeric
    );

-- Index referencing sides used for joins and latest-quarter filtering.
CREATE INDEX IF NOT EXISTS idx_property_neighborhood ON agency.property (neighborhood_id);
CREATE INDEX IF NOT EXISTS idx_listing_property ON agency.listing (property_id);
CREATE INDEX IF NOT EXISTS idx_listing_owner ON agency.listing (owner_client_id);
CREATE INDEX IF NOT EXISTS idx_listing_agent_agent ON agency.listing_agent (agent_id);
CREATE INDEX IF NOT EXISTS idx_deal_counterparty ON agency.deal (counterparty_client_id);
CREATE INDEX IF NOT EXISTS idx_deal_closed_on ON agency.deal (closed_on);
CREATE INDEX IF NOT EXISTS idx_financial_entry_deal ON agency.financial_entry (deal_id);
CREATE INDEX IF NOT EXISTS idx_financial_entry_booked_on ON agency.financial_entry (booked_on);

-- 3. Write functions
-- 5.1. Only editable descriptive staff fields are accepted. Values use parameters.
CREATE OR REPLACE FUNCTION agency.update_staff_field(
    p_staff_id bigint,
    p_column_name text,
    p_new_value text
) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = pg_catalog
AS $function$
DECLARE
    updated_rows integer;
BEGIN
    IF p_column_name IS NULL OR p_column_name NOT IN ('full_name', 'work_email', 'job_title') THEN
        RAISE EXCEPTION 'Unsupported staff column: %', p_column_name USING ERRCODE = '22023';
    END IF;
    IF p_new_value IS NULL OR btrim(p_new_value) = '' THEN
        RAISE EXCEPTION 'The new staff value must be nonempty' USING ERRCODE = '22023';
    END IF;

    EXECUTE format('UPDATE agency.staff SET %I = $1 WHERE staff_id = $2', p_column_name)
        USING p_new_value, p_staff_id;
    GET DIAGNOSTICS updated_rows = ROW_COUNT;
    IF updated_rows = 0 THEN
        RAISE EXCEPTION 'Unknown staff ID: %', p_staff_id USING ERRCODE = 'P0002';
    END IF;
END;
$function$;

-- 5.2. Reference a listing, agent and counterparty by business keys.
-- An exact replay confirms the existing receipt. A conflicting replay raises an error.
CREATE OR REPLACE FUNCTION agency.add_deal(
    p_deal_code text,
    p_listing_code text,
    p_agent_license text,
    p_counterparty_code text,
    p_agreed_price_eur numeric,
    p_closed_on date DEFAULT CURRENT_DATE
) RETURNS text
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = pg_catalog
AS $function$
DECLARE
    selected_listing agency.listing%ROWTYPE;
    selected_agent_id bigint;
    selected_client_id bigint;
    recorded_deal agency.deal%ROWTYPE;
    stored_price_eur numeric(14,2) := p_agreed_price_eur;
BEGIN
    SELECT listing.* INTO STRICT selected_listing
    FROM agency.listing AS listing
    WHERE listing.listing_code = p_listing_code
    FOR SHARE;

    SELECT agent.staff_id INTO STRICT selected_agent_id
    FROM agency.agent AS agent WHERE agent.license_number = p_agent_license;

    SELECT client.client_id INTO STRICT selected_client_id
    FROM agency.client AS client WHERE client.client_code = p_counterparty_code;

    IF p_closed_on IS NULL OR p_closed_on < selected_listing.listed_on THEN
        RAISE EXCEPTION 'The deal cannot close before the listing is published' USING ERRCODE = '22023';
    END IF;
    IF p_closed_on >= selected_listing.withdrawn_on THEN
        RAISE EXCEPTION 'The deal cannot close on or after the listing withdrawal date' USING ERRCODE = '22023';
    END IF;
    IF selected_client_id = selected_listing.owner_client_id THEN
        RAISE EXCEPTION 'The listing owner and counterparty must differ' USING ERRCODE = '22023';
    END IF;

    INSERT INTO agency.deal (deal_code, listing_id, closing_agent_id,
                            counterparty_client_id, closed_on, agreed_price_eur)
    VALUES (p_deal_code, selected_listing.listing_id, selected_agent_id,
            selected_client_id, p_closed_on, stored_price_eur)
    ON CONFLICT (deal_code) DO NOTHING
    RETURNING * INTO recorded_deal;

    IF NOT FOUND THEN
        SELECT deal.* INTO STRICT recorded_deal
        FROM agency.deal AS deal WHERE deal.deal_code = p_deal_code;

        IF (recorded_deal.listing_id, recorded_deal.closing_agent_id,
            recorded_deal.counterparty_client_id, recorded_deal.closed_on,
            recorded_deal.agreed_price_eur)
            IS DISTINCT FROM
           (selected_listing.listing_id, selected_agent_id, selected_client_id,
            p_closed_on, stored_price_eur) THEN
            RAISE EXCEPTION 'Deal code % already represents a different deal', p_deal_code
                USING ERRCODE = '23505';
        END IF;
    END IF;

    RETURN recorded_deal.receipt_reference;
END;
$function$;

-- 4. Synthetic data: six neighborhoods, 12 clients, 12 staff including six agents,
-- 12 properties, and eight listings including six closed deals per month for the latest three full months.
INSERT INTO agency.neighborhood (city_name, neighborhood_name)
SELECT 'Vilnius', neighborhood_name
FROM unnest(ARRAY['Antakalnis', 'Naujamiestis', 'Pavilnys', 'Senamiestis', 'Žirmūnai', 'Žvėrynas'])
    AS names(neighborhood_name)
ON CONFLICT (city_name, neighborhood_name) DO NOTHING;

INSERT INTO agency.client (client_code, full_name, email)
SELECT 'DEMO-C-' || client_number, 'Demo Client ' || client_number,
       'client' || client_number || '@example.test'
FROM generate_series(1, 12) AS numbers(client_number)
ON CONFLICT (client_code) DO NOTHING;

INSERT INTO agency.staff (staff_code, full_name, work_email, job_title)
SELECT 'DEMO-S-' || staff_number, 'Demo Staff ' || staff_number,
       'staff' || staff_number || '@example.test',
       CASE WHEN staff_number <= 6 THEN 'Property Agent' ELSE 'Operations Coordinator' END
FROM generate_series(1, 12) AS numbers(staff_number)
ON CONFLICT (staff_code) DO NOTHING;

INSERT INTO agency.agent (staff_id, license_number)
SELECT staff.staff_id, 'DEMO-A-' || agent_number
FROM generate_series(1, 6) AS numbers(agent_number)
JOIN agency.staff AS staff ON staff.staff_code = 'DEMO-S-' || agent_number
ON CONFLICT (license_number) DO NOTHING;

WITH demo_neighborhood AS (
    SELECT neighborhood_id, row_number() OVER (ORDER BY neighborhood_name COLLATE "C") AS area_number
    FROM agency.neighborhood
    WHERE city_name = 'Vilnius'
      AND neighborhood_name IN ('Antakalnis', 'Naujamiestis', 'Pavilnys', 'Senamiestis', 'Žirmūnai', 'Žvėrynas')
)
INSERT INTO agency.property (
    cadastral_number, neighborhood_id, street_address, property_type, floor_area_m2, room_count
)
SELECT 'DEMO-P-' || (2 * area.area_number - 2 + property_number),
       area.neighborhood_id, 'Example Street ' || (2 * area.area_number - 2 + property_number),
       CASE property_number WHEN 1 THEN 'APARTMENT' ELSE 'HOUSE' END,
       36 + area.area_number * 4 + property_number * 16, property_number + 1
FROM demo_neighborhood AS area
CROSS JOIN generate_series(1, 2) AS numbers(property_number)
ON CONFLICT (cadastral_number) DO NOTHING;

-- One temporary seed set drives all child inserts and keeps their business keys aligned.
CREATE TEMP TABLE demo_listings ON COMMIT DROP AS
SELECT to_char(month_start, 'YYYYMM') || '-' || listing_number AS seed_key,
       'DEMO-P-' || CASE WHEN listing_number <= 6
           THEN 2 * listing_number - (extract(month FROM month_start)::int % 2)
           ELSE 2 * (listing_number - 6) - (1 - extract(month FROM month_start)::int % 2)
       END AS property_code,
       'DEMO-C-' || listing_number AS owner_code,
       'DEMO-C-' || (listing_number + 6) AS counterparty_code,
       'DEMO-A-' || ((listing_number - 1) % 6 + 1) AS agent_license,
       'DEMO-A-' || (listing_number % 6 + 1) AS backup_license,
       CASE WHEN listing_number % 2 = 1 THEN 'SALE' ELSE 'RENT' END AS offer_type,
       month_start::date + listing_number - 1 AS listed_on,
       CASE WHEN listing_number <= 6 THEN month_start::date + listing_number + 11 END AS closed_on,
       CASE WHEN listing_number % 2 = 1 THEN 110000 + listing_number * 12000
            ELSE 520 + listing_number * 65 END AS initial_asking_eur
FROM generate_series(date_trunc('month', CURRENT_DATE) - interval '3 months',
                     date_trunc('month', CURRENT_DATE) - interval '1 month',
                     interval '1 month') AS months(month_start)
CROSS JOIN generate_series(1, 8) AS numbers(listing_number)
WHERE month_start >= DATE '2026-02-01';

INSERT INTO agency.listing (listing_code, property_id, owner_client_id, offer_type, listed_on)
SELECT 'DEMO-L-' || seed.seed_key, property.property_id, client.client_id, seed.offer_type, seed.listed_on
FROM pg_temp.demo_listings AS seed
JOIN agency.property AS property ON property.cadastral_number = seed.property_code
JOIN agency.client AS client ON client.client_code = seed.owner_code
ON CONFLICT (listing_code) DO NOTHING;

INSERT INTO agency.listing_agent (listing_id, agent_id)
SELECT listing.listing_id, agent.staff_id
FROM pg_temp.demo_listings AS seed
JOIN agency.listing AS listing ON listing.listing_code = 'DEMO-L-' || seed.seed_key
CROSS JOIN LATERAL (VALUES (seed.agent_license), (seed.backup_license)) AS assignment(license_number)
JOIN agency.agent AS agent ON agent.license_number = assignment.license_number
ON CONFLICT (listing_id, agent_id) DO NOTHING;

INSERT INTO agency.listing_price (listing_id, effective_on, asking_price_eur)
SELECT listing.listing_id, seed.listed_on + revision.day_offset,
       round(seed.initial_asking_eur * revision.price_factor, 2)
FROM pg_temp.demo_listings AS seed
JOIN agency.listing AS listing ON listing.listing_code = 'DEMO-L-' || seed.seed_key
CROSS JOIN (VALUES (0, 1.00), (7, 0.97)) AS revision(day_offset, price_factor)
ON CONFLICT (listing_id, effective_on) DO NOTHING;

-- Demonstrate the production insert API with natural keys, including on reruns.
DO $seed$
BEGIN
    PERFORM agency.add_deal('DEMO-D-' || seed.seed_key, 'DEMO-L-' || seed.seed_key,
                            seed.agent_license, seed.counterparty_code,
                            seed.initial_asking_eur * 0.96, seed.closed_on)
    FROM pg_temp.demo_listings AS seed
    WHERE seed.closed_on IS NOT NULL
      AND NOT EXISTS (
          SELECT 1 FROM agency.deal AS deal WHERE deal.deal_code = 'DEMO-D-' || seed.seed_key
      );
END;
$seed$;

INSERT INTO agency.financial_entry (entry_code, deal_id, booked_on, entry_type, amount_eur)
SELECT 'DEMO-F-' || seed.seed_key || '-' || entry.entry_type, deal.deal_id, deal.closed_on,
       entry.entry_type, entry.amount_eur
FROM pg_temp.demo_listings AS seed
JOIN agency.deal AS deal ON deal.deal_code = 'DEMO-D-' || seed.seed_key
CROSS JOIN LATERAL (
    VALUES ('COMMISSION', round(deal.agreed_price_eur *
                 CASE seed.offer_type WHEN 'SALE' THEN 0.02 ELSE 0.70 END, 2)),
           ('FEE', 50.00), ('EXPENSE', 35.00)
) AS entry(entry_type, amount_eur)
ON CONFLICT (entry_code) DO NOTHING;

INSERT INTO agency.financial_entry (entry_code, booked_on, entry_type, amount_eur)
SELECT DISTINCT 'DEMO-O-' || to_char(listed_on, 'YYYYMM'),
       date_trunc('month', listed_on)::date + 24, 'EXPENSE', 250.00
FROM pg_temp.demo_listings
ON CONFLICT (entry_code) DO NOTHING;

WITH seed_months AS (
    SELECT DISTINCT date_trunc('month', listed_on)::date AS month_start
    FROM pg_temp.demo_listings
)
INSERT INTO agency.market_observation (
    neighborhood_id, month_start, offer_type, source_name, sample_count, average_asking_eur_per_m2
)
SELECT neighborhood.neighborhood_id, seed_months.month_start, offer.offer_type,
       'Synthetic market survey', 18 + extract(month FROM seed_months.month_start)::int,
       offer.base_price + extract(month FROM seed_months.month_start) * offer.monthly_increment
FROM agency.neighborhood AS neighborhood
CROSS JOIN seed_months
CROSS JOIN (VALUES ('SALE', 2700.00, 25.00), ('RENT', 13.00, 0.15))
    AS offer(offer_type, base_price, monthly_increment)
WHERE neighborhood.city_name = 'Vilnius'
  AND neighborhood.neighborhood_name IN ('Antakalnis', 'Naujamiestis', 'Pavilnys',
                                         'Senamiestis', 'Žirmūnai', 'Žvėrynas')
ON CONFLICT (neighborhood_id, month_start, offer_type, source_name) DO NOTHING;

-- 5. Latest quarter represented by a closed deal or booked financial entry.
-- Aggregate deal and ledger facts independently, so multiple ledger rows do not inflate deals.
CREATE OR REPLACE VIEW agency.latest_quarter_performance AS
WITH latest_event AS (
    SELECT greatest(
        (SELECT max(closed_on) FROM agency.deal),
        (SELECT max(booked_on) FROM agency.financial_entry)
    ) AS event_date
), quarter_bounds AS (
    SELECT date_trunc('quarter', event_date)::date AS quarter_start,
           (date_trunc('quarter', event_date) + interval '3 months')::date AS next_quarter_start
    FROM latest_event
), deal_segment AS (
    SELECT deal.deal_id, deal.closed_on, deal.agreed_price_eur,
           neighborhood.city_name, neighborhood.neighborhood_name, listing.offer_type
    FROM agency.deal AS deal
    JOIN agency.listing AS listing USING (listing_id)
    JOIN agency.property AS property USING (property_id)
    JOIN agency.neighborhood AS neighborhood USING (neighborhood_id)
), quarter_facts AS (
    SELECT bounds.quarter_start, 'DEAL'::text AS scope, segment.city_name,
           segment.neighborhood_name, segment.offer_type,
           count(*) AS deal_count, sum(segment.agreed_price_eur) AS agreed_value_eur,
           0::numeric AS commissions_eur, 0::numeric AS fees_eur, 0::numeric AS expenses_eur
    FROM quarter_bounds AS bounds
    JOIN deal_segment AS segment
      ON segment.closed_on >= bounds.quarter_start AND segment.closed_on < bounds.next_quarter_start
    GROUP BY bounds.quarter_start, segment.city_name, segment.neighborhood_name, segment.offer_type

    UNION ALL

    SELECT bounds.quarter_start, CASE WHEN entry.deal_id IS NULL THEN 'OVERHEAD' ELSE 'DEAL' END,
           segment.city_name, segment.neighborhood_name, segment.offer_type,
           0, 0,
           coalesce(sum(entry.amount_eur) FILTER (WHERE entry.entry_type = 'COMMISSION'), 0),
           coalesce(sum(entry.amount_eur) FILTER (WHERE entry.entry_type = 'FEE'), 0),
           coalesce(sum(entry.amount_eur) FILTER (WHERE entry.entry_type = 'EXPENSE'), 0)
    FROM quarter_bounds AS bounds
    JOIN agency.financial_entry AS entry
      ON entry.booked_on >= bounds.quarter_start AND entry.booked_on < bounds.next_quarter_start
    LEFT JOIN deal_segment AS segment USING (deal_id)
    GROUP BY bounds.quarter_start, 2, segment.city_name, segment.neighborhood_name, segment.offer_type
)
SELECT quarter_start, scope, city_name, neighborhood_name, offer_type,
       sum(deal_count)::bigint AS deal_count,
       sum(agreed_value_eur) AS agreed_value_eur,
       sum(commissions_eur) AS commissions_eur,
       sum(fees_eur) AS fees_eur,
       sum(expenses_eur) AS expenses_eur,
       sum(commissions_eur + fees_eur - expenses_eur) AS net_operating_result_eur
FROM quarter_facts
GROUP BY quarter_start, scope, city_name, neighborhood_name, offer_type;

-- 6. Dedicated least-privilege manager login. Provision authentication out of band.
-- Connect via the server's approved authentication method. No password is stored here.
DO $role$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'real_estate_manager') THEN
        CREATE ROLE real_estate_manager LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
            NOINHERIT NOREPLICATION NOBYPASSRLS;
    END IF;
END;
$role$;
REVOKE ALL ON DATABASE real_estate_agency FROM PUBLIC;
REVOKE ALL ON SCHEMA public, agency FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA agency FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA agency FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA agency FROM PUBLIC, real_estate_manager;

-- These defaults apply to future objects created by the script owner in this database.
-- The PUBLIC function default is global within the database, so revoke it at that level.
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA agency GRANT SELECT ON TABLES TO real_estate_manager;
GRANT CONNECT ON DATABASE real_estate_agency TO real_estate_manager;
GRANT USAGE ON SCHEMA agency TO real_estate_manager;
GRANT SELECT ON ALL TABLES IN SCHEMA agency TO real_estate_manager;

COMMIT;

-- Examples (run separately in the real_estate_agency database):
-- Find currently marketed listings:
-- SELECT listing.listing_code, listing.offer_type, property.street_address
-- FROM agency.listing AS listing JOIN agency.property AS property USING (property_id)
-- WHERE listing.listed_on <= CURRENT_DATE
--   AND (listing.withdrawn_on IS NULL OR listing.withdrawn_on > CURRENT_DATE)
--   AND NOT EXISTS (
--       SELECT 1 FROM agency.deal AS deal
--       WHERE deal.listing_id = listing.listing_id AND deal.closed_on <= CURRENT_DATE
--   );
-- SELECT * FROM agency.latest_quarter_performance ORDER BY scope, city_name, neighborhood_name, offer_type;
-- SELECT agency.update_staff_field((SELECT staff_id FROM agency.staff WHERE staff_code = 'DEMO-S-1'),
--                                  'job_title', 'Senior Property Agent');

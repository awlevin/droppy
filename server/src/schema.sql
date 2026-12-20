-- Droppy schema. Idempotent: safe to run on every deploy.
-- Geohash columns use COLLATE "C" so prefix searches (cell LIKE 'tile%', or a
-- cell >= tile AND cell < tile || '~' range) can use plain btree indexes.

-- Raw uploads. Pruned after 90 days by GET /v1/admin/prune.
CREATE TABLE IF NOT EXISTS samples (
  id          uuid PRIMARY KEY,
  device_id   uuid NOT NULL,
  trip_id     uuid NOT NULL,
  carrier     text NOT NULL,
  t           timestamptz NOT NULL,
  lat         double precision NOT NULL,
  lon         double precision NOT NULL,
  acc         real NOT NULL,
  speed       real,
  course      real,
  outcome     text NOT NULL,
  rtt_ms      integer,
  radio       text,
  "trigger"   text NOT NULL,
  cell        text COLLATE "C" NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS samples_t_idx ON samples (t);

-- One row per pass (trip through a cell), per carrier. Kept forever; no device ids.
CREATE TABLE IF NOT EXISTS trip_cells (
  trip_id uuid NOT NULL,
  cell    text COLLATE "C" NOT NULL,
  carrier text NOT NULL,
  n_ok    integer NOT NULL DEFAULT 0,
  n_slow  integer NOT NULL DEFAULT 0,
  n_fail  integer NOT NULL DEFAULT 0,
  rtt_sum bigint NOT NULL DEFAULT 0,
  n_rtt   integer NOT NULL DEFAULT 0,
  first_t timestamptz NOT NULL,
  last_t  timestamptz NOT NULL,
  PRIMARY KEY (trip_id, cell, carrier)
);

CREATE INDEX IF NOT EXISTS trip_cells_carrier_cell_idx ON trip_cells (carrier, cell);

-- FCC claimed coverage: a 256-byte, 2-bit-per-cell bitmap per tile and carrier.
-- A missing row means "not imported".
CREATE TABLE IF NOT EXISTS fcc_tiles (
  tile       text COLLATE "C" NOT NULL,
  carrier    text NOT NULL,
  bits       bytea NOT NULL CHECK (octet_length(bits) = 256),
  as_of      date,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tile, carrier)
);

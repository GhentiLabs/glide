-- The X-Wing (ML-KEM-768 + X25519) key behind each receiving code. Null for codes from before it,
-- which stop working until their owner opens Shared with me in an updated app.
ALTER TABLE meeting_addresses ADD COLUMN public_key bytea;

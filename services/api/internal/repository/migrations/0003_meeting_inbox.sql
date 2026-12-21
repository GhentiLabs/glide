CREATE TABLE meeting_addresses (
    sub text PRIMARY KEY,
    address text NOT NULL UNIQUE
);
CREATE TABLE meeting_shares (
    id uuid PRIMARY KEY,
    sender text NOT NULL,
    recipient text NOT NULL REFERENCES meeting_addresses(sub),
    sealed bytea NOT NULL,
    sent_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX meeting_inbox ON meeting_shares(recipient, sent_at DESC);
CREATE INDEX meeting_outbox ON meeting_shares(sender, sent_at DESC);

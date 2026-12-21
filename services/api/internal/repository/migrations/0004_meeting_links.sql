CREATE TABLE meeting_links (
    id uuid PRIMARY KEY,
    owner text NOT NULL,
    sealed bytea NOT NULL,
    expires_at timestamptz NOT NULL DEFAULT now() + interval '7 days'
);
CREATE INDEX meeting_link_owner ON meeting_links(owner);
CREATE INDEX meeting_link_expiry ON meeting_links(expires_at);

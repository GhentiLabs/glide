package repository

import (
	"context"
	"sort"

	"github.com/jackc/pgx/v5"
)

type MeetingShare struct {
	ID     string `json:"id"`
	Sender string `json:"sender"`
	Sealed []byte `json:"sealed"`
}

func (r *Repository) RegisterInbox(ctx context.Context, sub, address string, publicKey []byte) error {
	_, err := r.pool.Exec(ctx, `INSERT INTO meeting_addresses(sub,address,public_key) VALUES($1,$2,$3)
        ON CONFLICT(sub) DO UPDATE SET address=EXCLUDED.address, public_key=EXCLUDED.public_key`, sub, address, publicKey)
	return err
}

// InboxKeys returns the public key behind each code it knows.
func (r *Repository) InboxKeys(ctx context.Context, addresses []string) (map[string][]byte, error) {
	rows, err := r.pool.Query(ctx, "SELECT address, public_key FROM meeting_addresses WHERE address=ANY($1) AND public_key IS NOT NULL", addresses)
	if err != nil {
		return nil, err
	}
	keys := map[string][]byte{}
	var address string
	var key []byte
	_, err = pgx.ForEachRow(rows, []any{&address, &key}, func() error {
		keys[address] = key
		return nil
	})
	return keys, err
}

type Delivery struct {
	ID      string `json:"id"`
	Address string `json:"address"`
	Sealed  []byte `json:"sealed"`
}

// Take inbox locks in a stable order. A stale code or full inbox rolls back the whole send.
func (r *Repository) SendMeetings(ctx context.Context, sender string, deliveries []Delivery) error {
	sort.Slice(deliveries, func(i, j int) bool { return deliveries[i].Address < deliveries[j].Address })
	return pgx.BeginFunc(ctx, r.pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "SELECT pg_advisory_xact_lock(hashtext($1))", sender); err != nil {
			return err
		}
		for _, d := range deliveries {
			var recipient string
			if err := tx.QueryRow(ctx, "SELECT sub FROM meeting_addresses WHERE address=$1 AND sub<>$2 FOR UPDATE", d.Address, sender).Scan(&recipient); err != nil {
				if err == pgx.ErrNoRows {
					return ErrNotFound
				}
				return err
			}
			tag, err := tx.Exec(ctx, `INSERT INTO meeting_shares(id,sender,recipient,sealed)
                SELECT $1,$2,$3,$4 WHERE (SELECT count(*) FROM meeting_shares WHERE recipient=$3)<50
                AND (SELECT count(*) FROM meeting_shares WHERE sender=$2 AND sent_at>now()-interval '1 day')<100
                ON CONFLICT DO NOTHING`, d.ID, sender, recipient, d.Sealed)
			if err != nil {
				return err
			}
			if tag.RowsAffected() == 0 {
				return ErrConflict
			}
		}
		return nil
	})
}

func (r *Repository) Inbox(ctx context.Context, sub string) ([]MeetingShare, error) {
	rows, err := r.pool.Query(ctx, `SELECT id::text,sender,sealed FROM meeting_shares WHERE recipient=$1 ORDER BY sent_at DESC`, sub)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[MeetingShare])
}

func (r *Repository) RemoveMeeting(ctx context.Context, sub, id string) error {
	_, err := r.pool.Exec(ctx, `DELETE FROM meeting_shares WHERE recipient=$1 AND id=$2`, sub, id)
	return err
}

func (r *Repository) CreateMeetingLink(ctx context.Context, owner, id string, sealed []byte) error {
	return pgx.BeginFunc(ctx, r.pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "SELECT pg_advisory_xact_lock(hashtext($1))", owner); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, "DELETE FROM meeting_links WHERE expires_at <= now()"); err != nil {
			return err
		}
		tag, err := tx.Exec(ctx, "INSERT INTO meeting_links(id, owner, sealed) SELECT $1,$2,$3 WHERE (SELECT count(*) FROM meeting_links WHERE owner=$2)<100 ON CONFLICT DO NOTHING", id, owner, sealed)
		if err == nil && tag.RowsAffected() == 0 {
			return ErrConflict
		}
		return err
	})
}

func (r *Repository) MeetingLink(ctx context.Context, id string) ([]byte, error) {
	var data []byte
	err := r.pool.QueryRow(ctx, "SELECT sealed FROM meeting_links WHERE id=$1 AND expires_at > now()", id).Scan(&data)
	if err == pgx.ErrNoRows {
		return nil, ErrNotFound
	}
	return data, err
}

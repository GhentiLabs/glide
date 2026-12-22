package app

import (
	"crypto/hpke"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"net/http"
	"regexp"

	"github.com/GhentiLabs/glide/services/api/internal/repository"
)

var addressPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}\.pq\.[A-Za-z0-9_-]{43}$`)

// registerInbox stores the caller's X-Wing public key. The receiving code carries the key's
// SHA-256, so senders can tell if the key they are given isn't the one behind the code.
func (a *App) registerInbox(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Address   string `json:"address"`
		PublicKey []byte `json:"publicKey"`
	}
	err := decodeJSON(w, r, jsonSlack, &input)
	if err == nil {
		hash := sha256.Sum256(input.PublicKey)
		_, bad := hpke.MLKEM768X25519().NewPublicKey(input.PublicKey)
		if bad != nil || !addressPattern.MatchString(input.Address) || input.Address != sub(r)+".pq."+base64.RawURLEncoding.EncodeToString(hash[:]) {
			err = fail(400, "bad_request", "Invalid receiving code")
		}
	}
	if err == nil {
		err = a.repo.RegisterInbox(r.Context(), sub(r), input.Address, input.PublicKey)
	}
	respond(w, r, 204, nil, err)
}

// inboxKeys takes the codes in the body, not the path, so who shares with whom stays out of access logs.
func (a *App) inboxKeys(w http.ResponseWriter, r *http.Request) {
	var addresses []string
	err := decodeJSON(w, r, jsonSlack, &addresses)
	if err == nil && (len(addresses) < 1 || len(addresses) > 20) {
		err = fail(400, "bad_request", "Choose 1 to 20 recipients")
	}
	var keys map[string][]byte
	if err == nil {
		keys, err = a.repo.InboxKeys(r.Context(), addresses)
	}
	if err == nil && len(keys) < len(addresses) {
		err = fail(404, "invalid_recipient", "Unknown receiving code")
	}
	respond(w, r, 200, keys, err)
}

const (
	maxTranscript = 512 << 10
	// HPKE with X-Wing: the encapsulated key comes first, a GCM tag last.
	xwingEncapsulatedBytes = 1120
	minHybridSealed        = xwingEncapsulatedBytes + 16
)

func (a *App) sendMeeting(w http.ResponseWriter, r *http.Request) {
	id, err := pathID(r)
	var d repository.Delivery
	if err == nil {
		err = decodeJSON(w, r, base64.StdEncoding.EncodedLen(maxTranscript)+jsonSlack, &d)
	}
	if err != nil {
		writeError(w, r, err)
		return
	}
	d.ID = id
	a.deliver(w, r, []repository.Delivery{d})
}

func (a *App) sendTeam(w http.ResponseWriter, r *http.Request) {
	var deliveries []repository.Delivery
	if err := decodeJSON(w, r, 20*(base64.StdEncoding.EncodedLen(maxTranscript)+jsonSlack), &deliveries); err != nil {
		writeError(w, r, err)
		return
	}
	a.deliver(w, r, deliveries)
}

func (a *App) deliver(w http.ResponseWriter, r *http.Request, deliveries []repository.Delivery) {
	if len(deliveries) < 1 || len(deliveries) > 20 {
		writeError(w, r, fail(400, "bad_request", "Choose 1 to 20 recipients"))
		return
	}
	seen := map[string]bool{}
	for _, d := range deliveries {
		if !uuidPattern.MatchString(d.ID) || seen[d.Address] || !addressPattern.MatchString(d.Address) || len(d.Sealed) <= minHybridSealed || len(d.Sealed) > maxTranscript {
			writeError(w, r, fail(400, "bad_request", "Invalid meeting envelope"))
			return
		}
		seen[d.Address] = true
	}
	err := a.repo.SendMeetings(r.Context(), sub(r), deliveries)
	if errors.Is(err, repository.ErrNotFound) {
		err = fail(404, "invalid_recipient", "Unknown receiving code")
	}
	if errors.Is(err, repository.ErrConflict) {
		err = fail(409, "share_limit", "Inbox full, duplicate or sending limit reached")
	}
	respond(w, r, 204, nil, err)
}

func (a *App) inbox(w http.ResponseWriter, r *http.Request) {
	items, err := a.repo.Inbox(r.Context(), sub(r))
	respond(w, r, 200, items, err)
}

func (a *App) removeMeeting(w http.ResponseWriter, r *http.Request) {
	id, err := pathID(r)
	if err == nil {
		err = a.repo.RemoveMeeting(r.Context(), sub(r), id)
	}
	respond(w, r, 204, nil, err)
}

package app

import (
	"encoding/base64"
	"errors"
	"net/http"
	"strings"

	"github.com/GhentiLabs/glide/services/api/internal/repository"
)

func (a *App) registerInbox(w http.ResponseWriter, r *http.Request) {
	var input struct{ Address string }
	err := decodeJSON(w, r, 512, &input)
	owner, key, _ := strings.Cut(input.Address, ".")
	raw, bad := base64.RawURLEncoding.Strict().DecodeString(key)
	if err == nil && (owner != sub(r) || bad != nil || len(raw) != 32 || len(key) != 43) {
		err = fail(400, "bad_request", "Invalid receiving code")
	}
	if err == nil {
		err = a.repo.RegisterInbox(r.Context(), owner, input.Address)
	}
	respond(w, r, 204, nil, err)
}

const maxTranscript = 512 << 10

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
		if !uuidPattern.MatchString(d.ID) || seen[d.Address] || len(d.Address) > 172 || len(d.Sealed) < 49 || len(d.Sealed) > maxTranscript {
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

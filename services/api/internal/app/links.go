package app

import (
	_ "embed"
	"errors"
	"net/http"

	"github.com/GhentiLabs/glide/services/api/internal/repository"
)

//go:embed share.html
var viewer []byte

//go:embed share.js
var reader []byte

func (a *App) createMeetingLink(w http.ResponseWriter, r *http.Request) {
	id, err := pathID(r)
	var body []byte
	if err == nil {
		body, err = readBody(w, r, maxTranscript)
	}
	if err == nil {
		err = checkSealed(body)
	}
	if err == nil {
		err = a.repo.CreateMeetingLink(r.Context(), sub(r), id, body)
	}
	if errors.Is(err, repository.ErrConflict) {
		err = fail(http.StatusConflict, "link_limit", "Duplicate ID or too many active links")
	}
	respond(w, r, http.StatusCreated, nil, err)
}

func (a *App) readMeetingLink(w http.ResponseWriter, r *http.Request) {
	id, err := pathID(r)
	var body []byte
	if err == nil {
		body, err = a.repo.MeetingLink(r.Context(), id)
	}
	if err != nil {
		writeError(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", "application/octet-stream")
	_, _ = w.Write(body)
}

func meetingViewer(w http.ResponseWriter, r *http.Request) {
	if _, err := pathID(r); err != nil {
		writeError(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; script-src 'self'; connect-src 'self'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'")
	_, _ = w.Write(viewer)
}

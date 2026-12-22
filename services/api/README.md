# Glide API

Sync and training uploads for Glide at `glide.ghenti.com`. The contract is [openapi.yaml](openapi.yaml).
It stores sealed records and audio and never decrypts them; it checks only their shape and size.

## Meeting sharing

Apply migrations 0003 to 0005 before enabling the inbox. Opening Shared with me registers the recipient’s X-Wing (ML-KEM-768 + X25519) public key using their unlocked Ghenti vault. The receiving code carries that key’s hash, so the sender’s app refuses a key the server swapped. Senders paste this code and explicitly send a transcript snapshot. The API sees the account IDs, receiving code, delivery time and sealed bytes. It never receives meeting audio or voiceprints. The copy remains until the recipient removes it, independent of the sender’s local meeting or sync settings. Resetting the vault can make earlier shares unreadable.

A team is a named list in the sender’s local Keychain. Team sends create an independently encrypted inbox item for each member in one database transaction. Members see the team name, not the other receiving codes. Removing a member affects future sends only.

Serve the public reader and its assets at /s/{id}, /s/{id}/data and /share.js on the same HTTPS origin as /v1. Share links are bearer capabilities. The key lives in the URL fragment and the browser decrypts locally. Do not add third-party scripts or analytics to this page. The server stops serving the ciphertext after seven days and discards expired rows on the next link creation.

## Run

```sh
go run ./cmd/server migrate   # apply migrations, then exit
go run ./cmd/server           # serve on :8080
```

Image: `docker build -t ghenti/glide-api services/api` (static binary `/glide-api` on distroless, port 8080).
On the ghenti-app chart: `command: [/glide-api]`, `migrate: [/glide-api, migrate]`, `probePath: /health`.

## Environment

| Variable | Default | |
|---|---|---|
| `PORT` | `8080` | |
| `SECRETS_ENV_FILE` | | `KEY="value"` file read first (`/run/secrets/app.env` in the cluster) |
| `AUTH_ISSUER` | `https://auth.ghenti.com/api/auth` | Token `iss` |
| `AUTH_AUDIENCE` | `https://glide.ghenti.com/v1` | Must be in the token's `aud` |
| `AUTH_JWKS_URL` | `https://auth.ghenti.com/jwks` | ES256 keys, refetched on an unknown `kid` |
| `DATABASE_URL` | | Postgres URL |
| `DATABASE_CREDENTIALS_FILE` | | `{"username","password"}`, re-read per connection (`/run/secrets/db.json`) |
| `S3_ENDPOINT`, `S3_REGION`, `S3_BUCKET` | region `garage` | Garage bucket for `glide/<sub>/audio/<id>` and `training/<id>` |
| `S3_CREDENTIALS_FILE` | | `{"access_key_id","secret_access_key"}`, re-read as it rotates (`/run/secrets/s3.json`) |
| `TRAINING_KEY_URL` | `http://127.0.0.1:8100/v1/transit/keys/glide-training` | OpenBao transit read-key, through the agent proxy |
| `TRAINING_XWING_PUBLIC_KEY` | required | X-Wing public key (base64) training items are also sealed to |

## Test

Tests need a Postgres server; each test creates and drops its own database. S3, the JWKS and OpenBao are local fakes.

```sh
TEST_DATABASE_URL='postgres://postgres@127.0.0.1:5432/postgres?sslmode=disable' go test ./...
```

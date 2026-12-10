# PIR server for the URL filter

This image serves the keyword database that the system URL filter asks when a URL may match. It is the second step of the check in [ADR 0038](../../docs/adr/0038-url-filter.md). The server never sees the URL: the system sends an encrypted query (private information retrieval with homomorphic encryption).

A URL is denied only when the prefilter in the app and this database both hold its host. A change of policy needs both the app and a new image.

## What the image holds

| Part | Source | Pinned to |
|---|---|---|
| Keyword rows | `URLFilterDatabase` (`Server/Sources/URLFilterDatabase`), run on the policy file | The repository |
| Database tool `PIRProcessDatabase` | [swift-homomorphic-encryption](https://github.com/apple/swift-homomorphic-encryption) | `a791290fea39e0e3e5bf461ac2caeeda660d4916` (`release/1.1`) |
| Service `PIRService` | [pir-service-example](https://github.com/apple/pir-service-example) | `00d107f46d587a889f0d5555034c02b8a71e2bdb`, with its own `Package.resolved` (`--force-resolved-versions`) |

The build fetches each commit by hash and stops when `git rev-parse HEAD` differs. It also stops when the `swift-homomorphic-encryption` revision in the `Package.resolved` of `pir-service-example` is not the one in the table. Nothing from the policy or the environment is baked in except the keyword rows.

## Build and run

From the repository root. The example policy denies `blocked.wardaxis.test`, the host of the Debug demo policy.

```bash
openssl rand -hex 24               # a token; put it in Server/.env as PIR_AUTH_TOKEN
docker compose -f Server/compose.yaml --profile pir up -d --build pir
curl -fsS http://127.0.0.1:8081/.well-known/private-token-issuer-directory -o /dev/null && echo up
```

The default stack (`docker compose -f Server/compose.yaml up`) does not start this service.

## Settings

Compose reads them from `Server/.env` (see `Server/.env.example`).

| Variable | Default | Required | Purpose |
|---|---|---|---|
| `PIR_AUTH_TOKEN` | None | Yes | Token of the Privacy Pass issuer; the app sends it as `URL_FILTER_PIR_TOKEN`. 16 to 512 characters from `A-Z a-z 0-9 . _ ~ + / = -`; generate with `openssl rand -hex 24`. The app applies the same rule (`URLFilterPIRSettings`) |
| `PIR_USE_CASE` | `com.agnidia.wardaxis.url.filtering` | No | Use case name: the app bundle ID plus `.url.filtering` |
| `PIR_POLICY_FILE` | `Server/PIR/policy.example.json` | No | Build argument: the policy for the database. The file must sit under `Server/PIR/`, because `Server/PIR/Dockerfile.dockerignore` lets nothing else of the tree into the build context |
| `PIR_PORT` | `8081` | No | Host port |
| `PIR_BIND` | `127.0.0.1` | No | Host address the port binds to |

The entry point refuses to start, and prints a fixed message, when the token or the use case is empty, too short or too long (the token), or holds another character. It never prints the token. It writes `service-config.json` to `/tmp` (memory only, mode `0600`) and starts `PIRService` on `0.0.0.0:8081` in the container.

## Policy file

The build runs `URLFilterDatabase` on the file. The tool reads it the way the app does: bounded size, `SchemaCodec`, policy validation. The build fails when:

| Case | Why |
|---|---|
| The file is missing, over 64 KiB, malformed, or invalid | The server must not ship a database from a document the app would refuse |
| The policy is `audit`, or has no enforcing deny rule with a host | A database with no row blocks nothing |

Which rules count is in ADR 0038 D1. In short: an enforcing, enabled deny rule with `destinationHosts` gives each host, with `*.` removed. The URL filter blocks the host and every subdomain. A default deny is not enforced; the tool prints a warning.

## Network

| Point | Detail |
|---|---|
| Transport | Plain HTTP. The service has no TLS |
| Default binding | `127.0.0.1` only |
| Test with an iPhone | Set `PIR_BIND` to the Mac's LAN address, and use `http://<Mac IP>:8081` in a Debug build. The Release app refuses a URL that is not `https` |
| Deployment | Put a TLS terminator in front. Do not publish port `8081` without one |
| Not part of the management server | The system URL filter sends a bearer token and no client certificate, so the service cannot sit behind the mutual TLS of `Server` (TB4) |

## Token

The token is not a Keychain secret: it ships inside every app bundle and only gates the issuer, as Apple's sample does. Keep it out of the repository: it comes from `Server/.env` (git-ignored). `docker inspect` shows it, as it shows any environment variable. Rotate it with a new value in both `Server/.env` and the app's `Configurations/local.xcconfig`, then `up -d` again.

## Logs

`PIRService` logs each request at `info`. It sees no URL and no keyword: the query is encrypted. Do not add request body logging.

## Checks

| Check | Command |
|---|---|
| Tool and text format | `cd Server && swift test --filter URLFilterDatabase` |
| Image builds | `docker build -f Server/PIR/Dockerfile -t wardaxis-pir .` |
| Entry point refuses an empty token | `docker run --rm wardaxis-pir` (exits with 64) |

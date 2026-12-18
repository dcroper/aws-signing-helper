# aws-signing-helper

Slim multi-architecture (`linux/amd64`, `linux/arm64`) container image for the official [AWS IAM Roles Anywhere credential helper](https://github.com/aws/rolesanywhere-credential-helper) (`aws_signing_helper`), with automatic PEM certificate chain splitting for CAs such as `step-ca`.

## Why the Wrapper Entrypoint?

Many internal CAs (including `step-ca`) write the leaf certificate and intermediate CA certificate(s) into a single PEM bundle (`client.crt`), whereas `aws_signing_helper` only reads the first certificate block from `--certificate` and expects intermediate certificates via `--intermediates`.

On container startup, `entrypoint.sh` automatically:
1. Reads `CLIENT_CERT_BUNDLE` (default `/certs/client.crt`).
2. Splits the first PEM block into `leaf.crt` and any remaining blocks into `intermediates.crt` inside a private `0700` `mktemp -d` directory under `/tmp` with `umask 077` (compatible with `read_only: true` + `tmpfs: [/tmp]`).
3. Passes `--certificate=<dir>/leaf.crt` (and `--intermediates=<dir>/intermediates.crt` when present) to `aws_signing_helper`.

If you pass `--certificate` explicitly or invoke `version` / `--help`, the entrypoint forwards all arguments directly to `aws_signing_helper`.

---

## Architecture (IMDSv2 Sidecar Pattern)

```mermaid
flowchart LR
    subgraph pod["Shared Container Network Namespace"]
        app["Application (AWS SDK / Traefik / boto3)"]
        helper["aws-signing-helper serve (:9911)"]
        app -- "IMDSv2 (127.0.0.1:9911)" --> helper
    end

    cert["Host X.509 Bundle (/certs/client.crt + .key)"]
    iam["AWS IAM Roles Anywhere"]

    cert -- "Read-only mount" --> helper
    helper -- "mTLS -> short-lived STS creds" --> iam
```

---

## Usage

### Docker Compose Sidecar (`serve` mode)

Attach `aws-signing-helper` to your application container's network namespace and point the application's AWS SDK to `http://127.0.0.1:9911`:

```yaml
services:
  app:
    image: your-app:latest
    environment:
      - AWS_REGION=us-east-1
      - AWS_EC2_METADATA_SERVICE_ENDPOINT=http://127.0.0.1:9911

  aws-signing-helper:
    image: ghcr.io/dcroper/aws-signing-helper:1
    restart: unless-stopped
    network_mode: "service:app"
    depends_on:
      - app
    read_only: true
    tmpfs:
      - /tmp:rw,noexec,nosuid,nodev,size=1m
    cap_drop:
      - ALL
    pids_limit: 64
    security_opt:
      - no-new-privileges:true
    environment:
      - TZ=UTC
    volumes:
      - /etc/aws-creds:/certs:ro
    command:
      - serve
      - --port=9911
      - --private-key=/certs/client.key
      - --trust-anchor-arn=${AWS_TRUST_ANCHOR_ARN}
      - --profile-arn=${AWS_PROFILE_ARN}
      - --role-arn=${AWS_ROLE_ARN}
```

### One-Shot Credential Fetch (`credential-process` mode)

```bash
docker run --rm --read-only --tmpfs /tmp \
  -v /etc/aws-creds:/certs:ro \
  ghcr.io/dcroper/aws-signing-helper:1 \
  credential-process \
  --private-key=/certs/client.key \
  --trust-anchor-arn="$AWS_TRUST_ANCHOR_ARN" \
  --profile-arn="$AWS_PROFILE_ARN" \
  --role-arn="$AWS_ROLE_ARN"
```

### Check Helper Version

```bash
docker run --rm ghcr.io/dcroper/aws-signing-helper:1 version
```

---

### Native Host Usage & Built-In Self-Update

On non-container Linux hosts, install `aws-signing-helper.bin` alongside `entrypoint.sh` (renamed `aws-signing-helper`) in the same directory (e.g. `~/bin/`). By default on native hosts, `aws-signing-helper` reads [`channels.txt`](https://dcroper.github.io/aws-signing-helper/channels.txt) (`key=value`) from GitHub Pages to resolve the newest immutable release tag for channel `1` (tracking all backwards-compatible `1.x` releases without auto-jumping to `2.0`), then downloads and SHA-256 verifies the release assets. You can pin a narrower channel (e.g. `1.8` or `1.8.7`), point directly at a private registry URL (e.g. Gitea Generic Package), or disable auto-updates via environment variables or an `aws-signing-helper.conf` file next to the wrapper:

```ini
# ~/bin/aws-signing-helper.conf (optional — defaults to GitHub Pages channels.txt, channel 1)
AWS_SIGNING_HELPER_CHANNEL=1
AWS_SIGNING_HELPER_AUTO_UPDATE=true
```

- **Hash-tracked:** Compares local SHA-256 hashes of both `aws-signing-helper.bin` and the wrapper against `SHA256SUMS`, so repo wrapper updates for the same upstream version are picked up too.
- **Safe & non-fatal:** Verifies SHA-256 and smoke-tests `version` in a temp directory before atomically swapping files; if the registry is unreachable, logs a warning to `stderr` and continues with the installed binary.
- **Disabled in containers:** Self-update is hard-disabled inside container images (detected via `/etc/aws-signing-helper.container`, `/.dockerenv`, or `/run/.containerenv`) so immutable containers are always updated by pulling a newer image tag.
- **Disable auto-update:** Set `AWS_SIGNING_HELPER_AUTO_UPDATE=false` in `aws-signing-helper.conf` or the environment.
- **Token permissions:** If you store `AWS_SIGNING_HELPER_UPDATE_TOKEN` in `aws-signing-helper.conf`, set `chmod 600 aws-signing-helper.conf`.
- **Manual update:** Run `aws-signing-helper self-update` anytime on native hosts.

---

## Environment Variables & Build Args

| Name | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `CLIENT_CERT_BUNDLE` | Runtime env / config | `/certs/client.crt` | Path to the leaf or bundled PEM certificate |
| `AWS_SIGNING_HELPER_BIN` | Runtime env / config | *(auto-detected)* | Optional explicit path to `aws-signing-helper.bin` (defaults to sibling `aws-signing-helper.bin`, then `/usr/local/bin/aws-signing-helper.bin`) |
| `AWS_SIGNING_HELPER_CONFIG` | Runtime env | `<script-dir>/aws-signing-helper.conf` | Optional path to a `KEY=VALUE` config file for native hosts |
| `AWS_SIGNING_HELPER_CHANNELS_URL` | Runtime env / config | `https://dcroper.github.io/aws-signing-helper/channels.txt` | Plain-text `key=value` channel manifest URL mapping channels (`1`, `1.8`, `1.8.7`, `latest`) to immutable release tags (ignored when `AWS_SIGNING_HELPER_UPDATE_URL` is set) |
| `AWS_SIGNING_HELPER_CHANNEL` | Runtime env / config | `1` | Channel key to look up in `channels.txt` (`1`, `1.8`, `1.8.7`, `latest`) |
| `AWS_SIGNING_HELPER_RELEASES_URL` | Runtime env / config | `https://github.com/dcroper/aws-signing-helper/releases/download` | Base download URL combined with the tag resolved from `channels.txt` |
| `AWS_SIGNING_HELPER_UPDATE_URL` | Runtime env / config | *(unset)* | Optional direct base URL hosting `SHA256SUMS`, `aws-signing-helper-linux-<arch>.bin`, and `aws-signing-helper.sh` (e.g. a Gitea Generic Package channel; bypasses `channels.txt`) |
| `AWS_SIGNING_HELPER_AUTO_UPDATE` | Runtime env / config | `true` *(native hosts only)* | Set to `false` to disable automatic self-update on credential invocations |
| `AWS_SIGNING_HELPER_UPDATE_TOKEN` | Runtime env / config | *(unset)* | Optional token (`Authorization: token ...`) sent over HTTPS only when `AWS_SIGNING_HELPER_UPDATE_URL` is explicitly set |
| `AWS_SIGNING_HELPER_UPDATE_ARCH` | Runtime env / config | *(auto from `uname -m`)* | Override target architecture (`amd64` or `arm64`) for self-update |
| `TZ` | Runtime env | `UTC` | Container timezone (`tzdata` is included) |
| `SIGNING_HELPER_VERSION` | Build arg | `1.8.7` | Upstream `aws_signing_helper` release version to install |
| `PKG_REV` | Build arg | `dev` | Packaging revision (`r1`, `r2`, ...) injected by CI for the full `org.opencontainers.image.version` OCI label (`1.8.7-r1`); defaults to `dev` for local builds |
| `TARGETARCH` | Build arg | `amd64` | Target architecture (`amd64` or `arm64`, set automatically by Buildx) |

---

## Building Locally

```bash
docker build -t aws-signing-helper:local .
docker run --rm aws-signing-helper:local version
```

---

## CI / Versioning & Native Packages

Releases use `<SIGNING_HELPER_VERSION>-r<N>` packaging revisions (`v1.8.7-r1`, `v1.8.7-r2`, `v1.8.8-r1`):

- **Revision bumping:** Any change to `SHA256SUMS` (upstream `aws_signing_helper` bump or wrapper edit) automatically cuts the next immutable `v<SIGNING_HELPER_VERSION>-r<N>` tag on `main` (resetting to `r1` when `SIGNING_HELPER_VERSION` changes). Commits that don't change `SHA256SUMS` (docs-only edits, weekly Debian base-image rebuilds) refresh the container image without cutting a redundant release.
- **Container & Gitea Generic Package channels:** `1.8.7-r1`, `1.8.7`, `1.8`, `1`, and `latest`.
- **Gitea Actions:** Publishes container + Linux `amd64` Generic Package, cuts `v<SIGNING_HELPER_VERSION>-r<N>` when `SHA256SUMS` changes, and (when `MIRROR_TOKEN` + `MIRROR_REPO` are configured) atomically mirrors only `main` and `v*` release tags to GitHub without exposing internal PR branches.
- **GitHub Actions:** `v*` tags create immutable multi-arch GitHub Releases (`aws-signing-helper-linux-amd64.bin`, `aws-signing-helper-linux-arm64.bin`, `aws-signing-helper.sh`, `SHA256SUMS`) and deploy `channels.txt` (`key=value`) to GitHub Pages. *(One-time repo setup: set **Settings → Pages → Source** to **GitHub Actions**, and under **Settings → Environments → `github-pages` → Deployment branches and tags**, allow tag pattern `v*` in addition to `main`.)*
- **Pull requests:** Build and smoke-test the image and entrypoint without pushing.

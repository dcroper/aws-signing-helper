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
    image: ghcr.io/dcroper/aws-signing-helper:1.8.7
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
  ghcr.io/dcroper/aws-signing-helper:1.8.7 \
  credential-process \
  --private-key=/certs/client.key \
  --trust-anchor-arn="$AWS_TRUST_ANCHOR_ARN" \
  --profile-arn="$AWS_PROFILE_ARN" \
  --role-arn="$AWS_ROLE_ARN"
```

### Check Helper Version

```bash
docker run --rm ghcr.io/dcroper/aws-signing-helper:1.8.7 version
```

---

### Native Host Usage & Built-In Self-Update

On non-container Linux hosts, install `aws-signing-helper.bin` alongside `entrypoint.sh` (renamed `aws-signing-helper`) in the same directory (e.g. `~/bin/`). By default on native hosts, `aws-signing-helper` tracks the GitHub Releases `channel-1` bundle (`https://github.com/dcroper/aws-signing-helper/releases/download/channel-1`, covering all `1.x` updates without jumping to `2.0`), or you can override the channel URL / disable auto-updates via environment variables or an `aws-signing-helper.conf` file next to the wrapper:

```ini
# ~/bin/aws-signing-helper.conf (optional — defaults to GitHub Releases channel-1)
AWS_SIGNING_HELPER_UPDATE_URL=https://github.com/dcroper/aws-signing-helper/releases/download/channel-1.8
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
| `AWS_SIGNING_HELPER_UPDATE_URL` | Runtime env / config | `https://github.com/dcroper/aws-signing-helper/releases/download/channel-1` | Base URL of a release/package channel hosting `SHA256SUMS`, `aws-signing-helper-linux-<arch>.bin`, and `aws-signing-helper.sh` (set empty `""` or `AUTO_UPDATE=false` to disable) |
| `AWS_SIGNING_HELPER_AUTO_UPDATE` | Runtime env / config | `true` *(native hosts only)* | Set to `false` to disable automatic self-update on credential invocations |
| `AWS_SIGNING_HELPER_UPDATE_TOKEN` | Runtime env / config | *(unset)* | Optional Gitea token (`Authorization: token ...`) for private package registries |
| `AWS_SIGNING_HELPER_UPDATE_ARCH` | Runtime env / config | *(auto from `uname -m`)* | Override target architecture (`amd64` or `arm64`) for self-update |
| `TZ` | Runtime env | `UTC` | Container timezone (`tzdata` is included) |
| `SIGNING_HELPER_VERSION` | Build arg | `1.8.7` | Upstream `aws_signing_helper` release version to install |
| `TARGETARCH` | Build arg | `amd64` | Target architecture (`amd64` or `arm64`, set automatically by Buildx) |

---

## Building Locally

```bash
docker build -t aws-signing-helper:local .
docker run --rm aws-signing-helper:local version
```

---

## CI / Image Tags & Native Packages

The workflow in `.github/workflows/build.yml` runs on both **Gitea Actions** and **GitHub Actions** (publishing to the Gitea Container Registry or GHCR automatically):

- Pushes to `main` and weekly scheduled security rebuilds publish container tags `:<SIGNING_HELPER_VERSION>`, `:<MAJOR.MINOR>`, `:<MAJOR>`, and `:latest`.
- Git tags (`v*`) publish the tag version in addition to the helper version tags (pre-release tags only publish their exact tag).
- On **GitHub Actions**, non-PR builds on `main` (and stable `v*` tags) also publish multi-arch native bundles (`aws-signing-helper-linux-amd64.bin`, `aws-signing-helper-linux-arm64.bin`, `aws-signing-helper.sh`, and `SHA256SUMS`) to rolling GitHub Releases (`channel-<MAJOR>`, `channel-<MAJOR.MINOR>`, plus exact `v*` tags), skipping upload when `SHA256SUMS` is unchanged.
- On **Gitea Actions**, non-PR builds publish the Linux `amd64` native bundle (`aws-signing-helper-linux-amd64.bin`, `aws-signing-helper.sh`, and `SHA256SUMS`) to the Gitea Generic Package Registry under `<SIGNING_HELPER_VERSION>`, `<MAJOR.MINOR>`, `<MAJOR>`, and `latest`, skipping upload when `SHA256SUMS` is unchanged.
- Pull requests build and smoke-test the image without pushing.

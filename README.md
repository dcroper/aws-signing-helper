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
    image: ghcr.io/<owner>/aws-signing-helper:1.8.6
    restart: unless-stopped
    network_mode: "service:app"
    depends_on:
      - app
    read_only: true
    tmpfs:
      - /tmp:rw,noexec,nosuid,nodev,size=1m
    security_opt:
      - no-new-privileges:true
    environment:
      - TZ=UTC
    volumes:
      - /etc/aws-creds/client.crt:/certs/client.crt:ro
      - /etc/aws-creds/client.key:/certs/client.key:ro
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
  -v /etc/aws-creds/client.crt:/certs/client.crt:ro \
  -v /etc/aws-creds/client.key:/certs/client.key:ro \
  ghcr.io/<owner>/aws-signing-helper:1.8.6 \
  credential-process \
  --private-key=/certs/client.key \
  --trust-anchor-arn="$AWS_TRUST_ANCHOR_ARN" \
  --profile-arn="$AWS_PROFILE_ARN" \
  --role-arn="$AWS_ROLE_ARN"
```

### Check Helper Version

```bash
docker run --rm ghcr.io/<owner>/aws-signing-helper:1.8.6 version
```

---

## Environment Variables & Build Args

| Name | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `CLIENT_CERT_BUNDLE` | Runtime env | `/certs/client.crt` | Path inside the container to the leaf or bundled PEM certificate |
| `TZ` | Runtime env | `UTC` | Container timezone (`tzdata` is included) |
| `SIGNING_HELPER_VERSION` | Build arg | `1.8.6` | Upstream `aws_signing_helper` release version to install |
| `TARGETARCH` | Build arg | `amd64` | Target architecture (`amd64` or `arm64`, set automatically by Buildx) |

---

## Building Locally

```bash
docker build -t aws-signing-helper:local .
docker run --rm aws-signing-helper:local version
```

---

## CI / Image Tags

The workflow in `.github/workflows/build.yml` runs on both **Gitea Actions** and **GitHub Actions** (publishing to the Gitea Container Registry or GHCR automatically):

- Pushes to `main` and weekly scheduled security rebuilds publish `:<SIGNING_HELPER_VERSION>`, `:<MAJOR.MINOR>`, and `:latest`.
- Git tags (`v*`) publish the tag version in addition to the helper version tags.
- Pull requests build and smoke-test the image without pushing.

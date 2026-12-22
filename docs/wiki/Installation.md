# Installation

This page covers how to install and run PentAGI: system requirements, the two supported installation methods (interactive installer and manual Docker Compose), first login, optional stacks, and building from source.

For a step-by-step first-run walkthrough that also covers testing your LLM and embedding providers, see [Installing and Configuring PentAGI](../../examples/guides/installation_configuration.md). The [README](../../README.md) remains the full configuration reference.

> [!IMPORTANT]
> PentAGI runs autonomous security testing. Only point it at systems you own or are explicitly authorized to test.

## Contents

- [Requirements](#requirements)
- [Windows 11: one-command setup](#windows-11-one-command-setup)
- [Option A: Interactive installer (recommended)](#option-a-interactive-installer-recommended)
- [Option B: Manual Docker Compose](#option-b-manual-docker-compose)
- [First login](#first-login)
- [Verify the installation](#verify-the-installation)
- [Optional stacks](#optional-stacks)
- [Exposing PentAGI on your network](#exposing-pentagi-on-your-network)
- [Running with Podman](#running-with-podman)
- [Production: separate worker node](#production-separate-worker-node)
- [Updating](#updating)
- [Building from source](#building-from-source)
- [Troubleshooting](#troubleshooting)

## Requirements

| Resource | Minimum |
| --- | --- |
| Container runtime | Docker with Docker Compose, or Podman |
| CPU | 2 vCPU |
| Memory | 4 GB RAM |
| Disk | 20 GB free |
| Network | Outbound internet access for pulling images and reaching LLM providers |
| LLM provider | At least one: OpenAI, Anthropic, Gemini, AWS Bedrock, Ollama, DeepSeek, GLM, Kimi, Qwen, MiniMax, or a custom OpenAI-compatible server |

PentAGI will not start useful work without at least one configured LLM provider. Search engine keys are optional but improve results.

## Windows 11: one-command setup

On a Windows 11 desktop, `scripts/windows/pentagi.ps1` automates this whole page: it installs WSL2, Git, and Docker Desktop with winget, creates `.env` with random secrets, imports your API keys, moves conflicting ports, starts the stack, tests your providers, replaces the default admin password, and opens the browser. It is safe to re-run at any point.

### By hand

1. Put at least one LLM key in `%USERPROFILE%\.pentagi\keys.env` (one `KEY=value` per line, for example `OPEN_AI_KEY=...`). Search keys such as `TAVILY_API_KEY` go in the same file. Keys in this file take priority over environment variables with the same name.
2. From a clone of this repository, double-click `scripts\windows\install-pentagi.cmd`, or run:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\windows\pentagi.ps1
   ```

3. Approve the Windows administrator (UAC) prompts. If WSL was just installed, restart Windows and run it again. On Docker Desktop's first launch, accept its license agreement.

When it finishes, the new admin password is in `%USERPROFILE%\.pentagi\admin-credentials.txt`, readable only by your Windows account.

Useful flags: `-WithGraphiti`, `-WithLangfuse`, `-WithObservability`, `-Lan` (expose on your network and add a firewall rule), `-SkipTests` (skip the provider tests, which make billable API calls), `-InstallDir <path>`.

Day-2 actions: `-Action status`, `logs`, `start`, `stop`, `update` (git pull, database backup, image pull, restart), `backup`, `uninstall` (add `-RemoveData` to delete all data), `doctor`.

### With Claude Code or Grok Build

The repository ships a `pentagi-windows` skill in `.claude/skills/`, which both Claude Code and Grok Build load. Open the repository folder in either tool (in Grok Build, trust the folder so it loads project skills) and run:

```text
/pentagi-windows install
```

or just ask, for example: "Install PentAGI with Graphiti and Langfuse." The agent runs the script without prompts and stops to ask you only for UAC approval, a restart, the Docker license, or a missing API key, which you type into the keys file yourself, never into the chat.

For a single headless run from a terminal:

```powershell
claude -p "Use the pentagi-windows skill to install PentAGI"
grok -p "Use the pentagi-windows skill to install PentAGI"
```

Headless runs still need you to approve shell commands unless you enable your tool's auto-approve mode. Only do that on a machine you trust.

### Apify in Claude Code and Grok Build

The repository's `.mcp.json` adds the [Apify MCP server](https://docs.apify.com/mcp), which lets either agent search Apify Store, run Actors, and read their results. Both tools load this file when you open the repository; approve the project MCP server when asked.

To sign in to your Apify account:

- **Claude Code:** run `/mcp`, select `apify`, then choose Authenticate and allow access in the browser.
- **Grok Build:** run `/mcps`, select the Apify server (marked "needs auth"), and press `i` to start the browser sign-in.

With this setup the server answers only after you sign in, including for Store searches. Running Actors uses your Apify credits; the agent is instructed to confirm each run with you first.

To check the connection from a terminal in the repository folder:

```bash
claude mcp get apify          # "Pending approval" -> "Needs authentication" -> "Connected"
grok --trust mcp doctor apify # "Auth required" until you sign in, then healthy
```

`grok mcp list` shows only servers from Grok's own config files, so it does not list the `.mcp.json` server; use `grok mcp doctor` instead. You can revoke access at any time in Apify Console under Settings, Integrations.

For Apify's extra workflow skills, you can also install its official plugin: `/plugin install apify` in the Claude Code CLI, or `grok plugin install apify/apify-grok-build-plugin` for Grok Build. Apify notes that plugin support in the Claude Code desktop app is still in development; the `.mcp.json` setup above does not depend on the plugin.

## Option A: Interactive installer (recommended)

The installer is a terminal UI that checks your system, writes a `.env` with sensible defaults, walks you through LLM and search provider setup, generates secure credentials and SSL certificates, and starts the stack.

### Download

| Platform | Architecture | Download |
| --- | --- | --- |
| Linux | amd64 | [installer-latest.zip](https://pentagi.com/downloads/linux/amd64/installer-latest.zip) |
| Linux | arm64 | [installer-latest.zip](https://pentagi.com/downloads/linux/arm64/installer-latest.zip) |
| Windows | amd64 | [installer-latest.zip](https://pentagi.com/downloads/windows/amd64/installer-latest.zip) |
| macOS | amd64 (Intel) | [installer-latest.zip](https://pentagi.com/downloads/darwin/amd64/installer-latest.zip) |
| macOS | arm64 (M-series) | [installer-latest.zip](https://pentagi.com/downloads/darwin/arm64/installer-latest.zip) |

If macOS flags the downloaded installer, make sure it came from the official links above and matches your CPU architecture before allowing it to run. See the [installer troubleshooting guide](../../backend/docs/installer/installer-troubleshooting.md).

### Run (Linux amd64 example)

```bash
mkdir -p pentagi && cd pentagi
wget -O installer.zip https://pentagi.com/downloads/linux/amd64/installer-latest.zip
unzip installer.zip
sudo ./installer
```

### Docker permissions

The installer talks to the Docker API through `/var/run/docker.sock`, so it needs one of:

- **Root (recommended for production):** `sudo ./installer`
- **Docker group (development only):**

  ```bash
  sudo usermod -aG docker $USER
  newgrp docker     # or log out and back in
  docker ps         # should work without sudo
  ```

  Membership in the `docker` group is root-equivalent. Only grant it to trusted users on controlled machines.

### What the installer does

1. **System checks:** Docker, network connectivity, and resource requirements.
2. **Environment setup:** creates and fills in `.env`.
3. **Provider configuration:** LLM providers and their credentials.
4. **Search engines:** DuckDuckGo, Google, Tavily, Firecrawl, Traversaal, Perplexity, Sploitus, Searxng, and the optional internal fallback engine.
5. **Security hardening:** random credentials and SSL certificates.
6. **Deployment:** starts PentAGI with Docker Compose.

The installer also has a maintenance menu, which you can use later to reset the default administrator password.

## Option B: Manual Docker Compose

### 1. Create a working directory

```bash
mkdir pentagi && cd pentagi
```

Alternatively, clone this repository and work from its root, where `docker-compose.yml` and `.env.example` already exist.

### 2. Get the environment file and example provider configs

```bash
curl -o .env https://raw.githubusercontent.com/vxcontrol/pentagi/master/.env.example
curl -o example.custom.provider.yml https://raw.githubusercontent.com/vxcontrol/pentagi/master/examples/configs/custom-openai.provider.yml
curl -o example.ollama.provider.yml https://raw.githubusercontent.com/vxcontrol/pentagi/master/examples/configs/ollama-llama318b.provider.yml
```

If you cloned the repository, use `cp .env.example .env` instead, and copy the provider files from `examples/configs/`.

### 3. Add at least one LLM provider

Edit `.env` and set credentials for one or more providers, for example:

```bash
OPEN_AI_KEY=your_openai_key
ANTHROPIC_API_KEY=your_anthropic_key
GEMINI_API_KEY=your_gemini_key

# Or a local Ollama server
OLLAMA_SERVER_URL=http://ollama-server:11434
```

Per-provider variables (Bedrock auth modes, custom servers, Ollama Cloud, and others) are documented in the provider sections of the [README](../../README.md#custom-llm-provider-configuration).

### 4. Change the security-related defaults

The shipped `.env.example` contains placeholder secrets. Change these before any real use:

| Variable | Default | Purpose |
| --- | --- | --- |
| `COOKIE_SIGNING_SALT` | `salt` | Signs session cookies and API tokens; set a long random value |
| `PENTAGI_POSTGRES_USER` / `PENTAGI_POSTGRES_PASSWORD` | `postgres` / `postgres` | PostgreSQL (pgvector) credentials |
| `NEO4J_PASSWORD` | `devpassword` | Neo4j credentials, used only with Graphiti |
| `LOCAL_SCRAPER_USERNAME` / `LOCAL_SCRAPER_PASSWORD` | `someuser` / `somepass` | Built-in browser scraper; keep `SCRAPER_PRIVATE_URL` in sync |
| `PUBLIC_URL` | `https://localhost:8443` | The URL users actually load |
| `CORS_ORIGINS` | `https://localhost:8443` | Every origin that will reach the UI |
| `SERVER_SSL_CRT` / `SERVER_SSL_KEY` | empty | Paths to your own certificate and key (mount them in `docker-compose.yml`) |

A quick way to generate a random value:

```bash
openssl rand -hex 32
```

Leave `TENANT_ID` empty unless several PentAGI installations share a database, worker node, Neo4j, or Langfuse. See [Multi-Instance Deployment](../../backend/docs/config.md#multi-instance-deployment-tenant_id).

### 5. (Optional) Strip inline comments

If you want to use `.env` as an `envFile` in VS Code or another IDE, remove the inline comments:

```bash
perl -i -pe 's/\s+#.*$//' .env
```

### 6. Start the stack

```bash
curl -O https://raw.githubusercontent.com/vxcontrol/pentagi/master/docker-compose.yml   # skip if you cloned the repo
docker compose up -d
```

The core stack starts these containers:

| Container | Image | Default binding | Role |
| --- | --- | --- | --- |
| `pentagi` | `vxcontrol/pentagi:latest` (override with `PENTAGI_IMAGE`) | `127.0.0.1:8443` | Web UI, REST and GraphQL API, agent orchestration |
| `pgvector` | `vxcontrol/pgvector:latest` | `127.0.0.1:5432` | PostgreSQL with pgvector for data and embeddings |
| `pgexporter` | `postgres-exporter` | `127.0.0.1:9187` | PostgreSQL metrics |
| `scraper` | `vxcontrol/scraper:latest` | `127.0.0.1:9443` | Headless browser used by agents |

The `pentagi` container runs as root by default because it manages worker containers through `docker.sock`. If you connect to Docker over TCP/TLS instead of the socket, you can drop root and run as the built-in `pentagi` user.

## First login

Open [https://localhost:8443](https://localhost:8443) (or your `PUBLIC_URL`) and accept the self-signed certificate warning.

- **Email:** `admin@pentagi.com`
- **Password:** `admin`

Change the password immediately after the first login. New passwords must be either 16 or more characters, or 8 to 15 characters with at least one lowercase letter, one uppercase letter, one digit, and one of `!@#$&*`.

There is no public sign-up page. Administrators can manage additional local users through the Users REST API (`/api/v1/users/`); the Swagger UI is at `https://localhost:8443/api/v1/swagger/index.html`.

## Verify the installation

```bash
docker compose ps                 # all containers should be running/healthy
docker compose logs -f pentagi    # wait until the backend reports it is ready
```

Then confirm your providers work before starting a real flow:

```bash
# LLM provider and agent capabilities
docker exec -it pentagi /opt/pentagi/bin/ctester -verbose

# Embedding provider
docker exec -it pentagi /opt/pentagi/bin/etester test -verbose
```

If `ctester` reports tool-call or function-call errors on a custom, llama.cpp, vLLM, or SGLang backend, the cause is usually that backend's tool-call parser. See the [README troubleshooting notes](../../README.md#troubleshooting-tool-call-function-call-parser-errors).

The default embedding provider is OpenAI. When `EMBEDDING_URL` and `EMBEDDING_KEY` are empty and `EMBEDDING_PROVIDER=openai`, PentAGI reuses `OPEN_AI_SERVER_URL` and `OPEN_AI_KEY`. If you change the embedding provider or model later, flush and reindex the knowledge base.

## Optional stacks

These are separate compose files. Start the core `docker-compose.yml` first, because it creates the shared `pentagi-network`, `observability-network`, and `langfuse-network` networks.

| Stack | Compose file | Enable with |
| --- | --- | --- |
| Graphiti knowledge graph (Neo4j) | `docker-compose-graphiti.yml` | `GRAPHITI_ENABLED=true`, `GRAPHITI_URL`, `NEO4J_*` |
| Langfuse LLM analytics | `docker-compose-langfuse.yml` | Langfuse variables in `.env` |
| Observability (Grafana, OpenTelemetry) | `docker-compose-observability.yml` | Observability variables in `.env` |

```bash
docker compose -f docker-compose.yml -f docker-compose-graphiti.yml up -d
docker compose -f docker-compose.yml -f docker-compose-langfuse.yml up -d
docker compose -f docker-compose.yml -f docker-compose-observability.yml up -d
```

## Exposing PentAGI on your network

By default PentAGI only listens on `127.0.0.1`. To reach it from other machines:

1. Update `.env`, using your server's real IP or hostname (never `0.0.0.0` in URLs):

   ```bash
   PENTAGI_LISTEN_IP=0.0.0.0
   PENTAGI_LISTEN_PORT=8443
   PUBLIC_URL=https://192.168.1.100:8443
   CORS_ORIGINS=https://localhost:8443,https://192.168.1.100:8443
   ```

2. Recreate the containers:

   ```bash
   docker compose down
   docker compose up -d --force-recreate
   ```

3. Check the binding with `docker ps | grep pentagi`. You should see `0.0.0.0:8443->8443/tcp`. If it still shows `127.0.0.1`, set the port mapping in the `pentagi` service of `docker-compose.yml` to `"0.0.0.0:8443:8443"` and recreate again.

4. Open the firewall:

   ```bash
   # Ubuntu/Debian (UFW)
   sudo ufw allow 8443/tcp && sudo ufw reload

   # CentOS/RHEL (firewalld)
   sudo firewall-cmd --permanent --add-port=8443/tcp && sudo firewall-cmd --reload
   ```

## Running with Podman

Podman is supported. In **rootful** mode the default configuration works unchanged.

In **rootless** mode the scraper cannot bind privileged port 443, so move it to port 3000:

1. In the `scraper` service of `docker-compose.yml`, change `expose` to `3000/tcp` and the port mapping to `"${SCRAPER_LISTEN_IP:-127.0.0.1}:${SCRAPER_LISTEN_PORT:-9443}:3000"`.
2. In `.env`, switch the scraper URL to HTTP on port 3000:

   ```bash
   SCRAPER_PRIVATE_URL=http://someuser:somepass@scraper:3000/
   ```

3. Recreate and test:

   ```bash
   podman-compose down
   podman-compose up -d --force-recreate
   podman exec -it pentagi wget -O- "http://someuser:somepass@scraper:3000/html?url=http://example.com"
   ```

These changes also work under Docker. Full details are in [Running PentAGI with Podman](../../README.md#running-pentagi-with-podman).

## Production: separate worker node

For production or security-sensitive environments, run agent workloads on a dedicated worker node, reached over TLS through a hardened Docker-in-Docker daemon. This keeps untrusted tool execution and test traffic off the main server.

If agents need `docker` inside their sandbox, prefer a hardened dind endpoint over mounting a Docker socket:

```bash
DOCKER_INSIDE=true
DOCKER_SOCKET=
DOCKER_INSIDE_HOST=tcp://10.0.0.5:3376
DOCKER_INSIDE_TLS_VERIFY=1
DOCKER_INSIDE_CERT_PATH=/etc/docker/dind/certs/client
```

Mounting the host socket with `DOCKER_SOCKET` gives an autonomous agent full control of the host's Docker daemon; only do this on single-node development machines.

See [Worker Node Setup](../../examples/guides/worker_node.md) and [Worker Docker Access](../../backend/docs/docker.md#worker-docker-access).

## Updating

```bash
docker compose pull
docker compose up -d
```

If you run optional stacks, include their compose files in both commands. When upgrading Graphiti, update `.env`, `docker-compose-graphiti.yml`, the Graphiti image, and its preset directory together; pulling only a new image can keep older compose defaults.

Back up the `pentagi-postgres-data` and `pentagi-data` volumes before major upgrades. Flow data, logs, and the knowledge graph can contain credentials and exploitation evidence, so protect backups accordingly.

## Building from source

### Docker image

```bash
# Versioned build (Linux/macOS)
source ./scripts/version.sh
docker build \
  --build-arg PACKAGE_VER=$PACKAGE_VER \
  --build-arg PACKAGE_REV=$PACKAGE_REV \
  -t pentagi:$PACKAGE_VER .

# Quick development build
docker build -t pentagi:dev .
```

On Windows, load the version with `. .\scripts\version.ps1` and use `$env:PACKAGE_VER` / `$env:PACKAGE_REV`. To run your image, set `PENTAGI_IMAGE=pentagi:dev` in `.env` and run `docker compose up -d`.

### Local development

Requirements: Go 1.26, Node.js 24 with pnpm (via corepack), Docker, and PostgreSQL (the `pgvector` container works).

```bash
# Backend
cd backend
go mod download
go build -trimpath -o pentagi ./cmd/pentagi
go test ./...

# Frontend (dev server on http://localhost:8000)
cd frontend
pnpm install
pnpm run dev
```

Code generation steps (Swagger, GraphQL, sqlc) are listed in the [Development section of the README](../../README.md#development).

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| Error about `pentagi-network`, `observability-network`, or `langfuse-network` | Start the core `docker-compose.yml` first, then the optional stacks |
| `permission denied` on `/var/run/docker.sock` | Run the installer with `sudo`, or add your user to the `docker` group (development only) |
| UI loads but login or API calls fail from another machine | `PUBLIC_URL` and `CORS_ORIGINS` must use the real IP or hostname, not `0.0.0.0` |
| Port still bound to `127.0.0.1` after changing `.env` | Recreate with `--force-recreate`, or set the port mapping directly in `docker-compose.yml` |
| Scraper fails under rootless Podman | Move the scraper to port 3000 over HTTP (see [Running with Podman](#running-with-podman)) |
| Flows stall on tool or function calls with a local model | Run `ctester`; check the backend's tool-call parser settings |
| Lost the admin password | Use the installer's maintenance menu to reset `admin@pentagi.com` |

Installer-specific issues are covered in the [installer troubleshooting guide](../../backend/docs/installer/installer-troubleshooting.md).

## Next steps

- [How to Use PentAGI After Login](../../README.md#how-to-use-pentagi-after-login): create your first flow, use templates, and review results.
- [Running PentAGI with vLLM and Qwen3.5-27B-FP8](../../examples/guides/vllm-qwen35-27b-fp8.md): a fully local LLM setup.

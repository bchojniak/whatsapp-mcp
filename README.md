# WhatsApp MCP

A Model Context Protocol (MCP) server for searching WhatsApp conversations,
reading message context, retrieving attachments, and optionally sending text.
It links one person's own WhatsApp account and keeps a searchable archive on
storage that belongs to that installation. Reading is enabled by default.
Sending text requires that person to ask for it, plus an explicit client grant
and service setting.

## Install

These steps are for an agent installing this server for the person who asked
for it. This repository page is the whole handoff.

Use that person's WhatsApp account, a new store, and keys generated in this
checkout. Keep `.access`, QR codes, and database files private to this
installation. Leave other people's sessions, message databases, client keys,
tunnel credentials, Tailscale tailnets, and hosting accounts unused, including
anything belonging to this repository's author. Do not paste secrets into chat.

1. **Ask where the worker should run, and how much history to request.**
   The worker is the Go bridge and the Python MCP server in this repository,
   packaged as the container image built from the root `Dockerfile`. It needs
   a persistent private volume at `/data` for the linked-device session and
   the archive. Docker Compose, Railway, Tailscale, and an OpenAI tunnel are
   optional ways to run or reach that image. Pick one only when it matches
   where this person wants the worker to stay available. Run one bridge for
   the session.

   `--history-days` is required and accepts `0` through `3650`. `0` requests
   all available history. When they have no preference, use `30`. WhatsApp
   may deliver less than requested.

2. **Prepare this installation.** From the repository root, with Python 3.11
   or later:

   ```sh
   python3 deploy/prepare_install.py --no-tunnel --history-days HISTORY_DAYS
   ```

   Leave `--allow-send-text` off. Add it only after they explicitly agree to
   enable text sending. When they explicitly want an OpenAI tunnel, omit
   `--no-tunnel` and pass `--tunnel-id` plus `--api-key-file` instead. The
   key file must be mode `0600` and must come from their own OpenAI account.
   The helper writes `.access/worker.env`, `.access/clients.json`, and a
   client key file. That directory is gitignored. Do not print it.

3. **Start the worker on the store it will keep.** Load `.access/worker.env`.
   Mount a persistent volume at `/data`. Leave the bridge and the pairing
   endpoint on loopback inside the worker. The image binds MCP to
   `127.0.0.1` inside the container. To publish it on the host, set
   `WHATSAPP_MCP_HOST=0.0.0.0` and map port 8000 to the host's loopback only.
   Do not add a public domain or TCP proxy.

   The included Compose file is one way to do that on a computer that already
   has Docker Compose:

   ```sh
   docker compose up --build -d
   ```

   It listens at `http://127.0.0.1:8000/mcp`. Deleting that Compose volume
   deletes the session and archive. See [Compose example](docs/LOCAL_DOCKER.md).

   Railway is one hosted option, as a new project in this person's own
   account. Open [Railway installation](docs/INSTALLATION.md) and
   [Railway deployment](RAILWAY.md) when they choose Railway.

4. **Have them link WhatsApp.** The first start waits for a QR scan. For the
   included Compose service, open a private pairing page on this computer:

   ```sh
   python3 deploy/pair_account.py serve --compose-service whatsapp-mcp
   ```

   For a Railway worker, pass that service's own project, environment, and
   service IDs, as [Railway installation](docs/INSTALLATION.md) describes. On
   another host, keep the pairing port unpublished and reach loopback inside
   the worker the way that host already allows. The QR stays on the computer
   they are using.

   They scan with **WhatsApp → Settings → Linked devices → Link a device**.
   WhatsApp may say it is syncing history. Confirm with `pair_account.py status`
   and the same connection arguments used for `serve`. For the included
   Compose service:

   ```sh
   python3 deploy/pair_account.py status --compose-service whatsapp-mcp
   ```

   Wait until the status is `connected`.

5. **Keep the saved session.** After both `messages.db` and `whatsapp.db`
   exist in the store, remove `WHATSAPP_ALLOW_FRESH_STORE` and
   `WHATSAPP_PAIRING_MODE` from `.access/worker.env`, from
   `.access/railway-variables.json`, and from the running service
   environment. Restart the worker on the same volume. Stop the pairing
   helper.

6. **Connect their MCP client.** Use Streamable HTTP and the header
   `X-WhatsApp-MCP-Key`. For the included Compose file the URL is
   `http://127.0.0.1:8000/mcp` and the key is the contents of
   `.access/local-client.key`. A tunnel installation uses
   `.access/openai-tunnel.key` for that client instead. The client must send
   a custom HTTP header.
   There is no stdio transport. Keep the key out of the URL. A client on
   another machine needs a private route this person chose, such as their
   own Tailscale tailnet or their own OpenAI tunnel. See
   [client authentication](CLIENT_AUTH.md).

7. **Check reading.** Through their client, call `get_sync_status`,
   `list_chats`, and a search for a message they know. Record the history
   that actually arrived. A finished sync, an empty queue, or a completed
   backfill leaves coverage unknown.

8. **Leave sending off unless they ask.** Ask whether they want text
   sending. When they do, enable it as described in
   [text sending](docs/SENDING.md) and agree on the exact recipient and text
   before any real send. Permission to send is not a reason to send on the
   agent's own initiative.

When you finish, tell them whether the worker is running, whether WhatsApp
is connected, what history coverage you observed, whether text sending is
off or on, and how the client is connected. Leave the key out of that report.

## How it works

A Go bridge built on Whatsmeow connects as a WhatsApp linked device. It saves
messages and contact identities in SQLite. A Python MCP server exposes tools
through authenticated Streamable HTTP.

The root `Dockerfile` packages those two processes as one worker image. The
entrypoint keeps the bridge and the pairing endpoint on loopback and serves
MCP on port 8000. Run that image on any host that keeps a private `/data`
volume for this installation. The included Compose file binds host access to
`127.0.0.1:8000`. Tailscale and an OpenAI Secure MCP Tunnel are optional
private routes for a client that is not on that host. Every MCP route checks
client keys and tool permissions. See [client authentication](CLIENT_AUTH.md).

## Tools

| Tool | Purpose |
| --- | --- |
| `search_contacts` | Find contacts by name or phone number. |
| `list_chats` | List and filter conversations. |
| `get_chat` | Read conversation metadata. |
| `get_direct_chat_by_contact` | Find a direct conversation by phone number. |
| `get_contact_chats` | Find conversations involving a contact. |
| `get_last_interaction` | Read the latest stored interaction with a contact. |
| `list_messages` | Search messages and attachments by text, conversation, sender, date, or media type. |
| `get_message_context` | Read messages around a specific message. |
| `get_message_identity` | Inspect retained source identifiers and known aliases. |
| `download_media` | Retrieve available images, audio, videos, and documents. |
| `get_sync_status` | Inspect connection, archive, ingestion, and history recovery status. |
| `send_message` | Send text with explicit permission and a persistent request ID. |

`send_message` is available when read-only mode is disabled; each caller still
needs an explicit grant. File and voice-note sending are not exposed through
MCP. See [text sending](docs/SENDING.md) for setup and outcome handling.

Search supports substring matching and ranked full-text matching. It searches
the stored archive, rather than requesting a new import for every query.
Structured results include message references, context, pagination, and coverage
information. See the [technical reference](docs/TECHNICAL_REFERENCE.md) for tool
parameters and retrieval behavior.

## History and synchronization

- **Initial synchronization:** WhatsApp supplies available history when a new
  device is linked.
- **Backfill:** the bridge requests older messages using stored anchors and
  persistent per-conversation checkpoints.
- **Live synchronization:** the connected bridge saves new messages while
  history recovery continues independently.

The setup helper requires a history period: a positive number of days or `0`
for all available history. Positive backfill targets are fixed when the run is
created; restarts resume saved progress. Changing the target requires a new run
ID. Previously imported messages are retained.

WhatsApp controls which messages it delivers. A finished transfer, quiet queue,
or completed backfill does not establish complete history. Compare important
missing messages against the phone. See [initial synchronization](docs/INITIAL_HISTORY_SYNC.md)
and [history coverage](DATA_COMPLETENESS.md).

## Storage and availability

The archive and linked-device session live on the server's persistent storage.
Media is downloaded on demand. Missing or expired files may be unavailable;
automatic transcription is not included.

Stored messages remain searchable during a WhatsApp disconnect while the MCP
server runs. Stopping the worker pauses access and new-message ingestion.
Restarting with the same storage preserves the archive and session; recovery of
messages missed during an outage is not guaranteed.

Each installation uses its own account, keys, and storage. When a client invokes
a tool, the returned messages or media are available to that client and its AI
provider. Client grants cover tools across the stored archive, rather than
individual conversations. Keep credentials and database backups private.

## Documentation

Install from the section above. The host guides are optional:

- [Compose example](docs/LOCAL_DOCKER.md): run the image on a computer with Docker Compose.
- [Railway installation](docs/INSTALLATION.md): optional Railway project, pairing, and verification.
- [Railway deployment](RAILWAY.md): Railway worker settings, persistent storage, backups, and recovery.
- [Client authentication](CLIENT_AUTH.md): keys, permissions, and private connection routes.
- [Text sending](docs/SENDING.md): activation, request IDs, and uncertain outcomes.
- [Initial synchronization](docs/INITIAL_HISTORY_SYNC.md) and [history coverage](DATA_COMPLETENESS.md).
- [Message identities](MESSAGE_IDENTITY.md): aliases, retained sources, and identity limitations.
- [Technical reference](docs/TECHNICAL_REFERENCE.md): retrieval, ingestion, diagnostics, and configuration.
- [Contributing guidance](AGENTS.md): repository conventions and verification commands.

## License and upstream projects

This project derives from [Luke Harries's WhatsApp MCP](https://github.com/lharries/whatsapp-mcp)
and retains its [MIT license](LICENSE). The Go bridge uses
[Whatsmeow](https://github.com/tulir/whatsmeow), licensed under MPL-2.0.
Dependency licenses remain applicable to their respective components.

This is a third-party integration with WhatsApp's linked-device protocol, not
the official WhatsApp Business Platform API. It is not affiliated with or
endorsed by WhatsApp or Meta. Protocol changes can affect compatibility.

Report vulnerabilities privately using the [security policy](SECURITY.md).
See [publication preparation](docs/PUBLISHING.md) for exporting source separately
from private repository history and runtime data.

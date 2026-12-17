# cl-module-agent

## The problem

Developing a `cl_module` normally means installing the Istari Agent on a real
machine, registering it against the platform, and redeploying/reinstalling
every time you want to test a change. That's slow, and it's easy to end up
with a machine full of half-configured agents just for iterating on module
code.

## What this is

A containerized Istari Agent for rapid development and testing of custom
`cl_module`s. It spins up an Ubuntu-based agent with your `cl_modules/`
directory mounted straight from the host, so you can edit a module on disk
and have the agent pick it up on its next restart — no reinstalling, no
re-registering, no redeploying a new agent.

The agent's identity (its registration, private key, agent ID) is stored in
Docker-managed volumes, not the image, so rebuilding the container never
creates a "new" agent on the platform.

## Use cases

- Iterating on a `cl_module`'s logic and re-running real jobs against it
  without touching agent install/registration each time.
- Reproducing a module bug in an isolated, disposable environment instead of
  a shared/production agent.
- Burning down a backlog of queued jobs faster by running many disposable
  agents against the same module in parallel (see "Scaling to multiple
  agents" below).

## How it works

- `Dockerfile` — stock `ubuntu:24.04` with the `istari-agent` package and the
  `stari` CLI installed.
- `entrypoint.sh` — on container start, authenticates the `stari` CLI with
  your user access key, uses it to create and register the agent's own key
  (idempotent — skips re-init if already configured),
  patches the config for headless mode (the agent's system-tray code crashes
  without a display otherwise), and starts the agent.
- `cl_modules/` — bind-mounted onto the agent's `istari_modules` directory.
  Whatever's on disk here is exactly what the agent sees; nothing is copied
  or installed.
- Two named volumes persist agent identity/config across rebuilds and
  restarts.

**Note:** the agent scans `istari_modules` once at startup — it does not
hot-reload. Adding or editing a module requires a `docker compose restart`,
but never a rebuild or re-registration.

## Usage

1. **Configure credentials**

   ```
   cp .env.example .env
   ```

   Fill in `API_URL` — the "API URL" under Settings > Developer Settings >
   Endpoints in the web app. (The old `REGISTRY_URL` is no longer needed:
   the gateway routes `<API_URL>/registry` itself.) `USER_CREDENTIALS_PATH`
   is the host path of your access key JSON (see below); leave the default
   if the file sits next to `docker-compose.yml`.

   PATs are deprecated on platform versions with the Identity Service
   enabled — auth is key-based on both sides now:

   - **Your key (`user_credentials.json`):** this is a *user* access key —
     yours, not the agent's. In the web app, go to Settings > Developer
     Settings > Keys > Generate Key while signed in as yourself (you must
     be an admin — creating agents is admin-gated), download the
     credentials JSON (`{clientId, keyId, key}`), and save it as
     `user_credentials.json` next to `docker-compose.yml`. To keep it
     elsewhere, set `USER_CREDENTIALS_PATH` in `.env` to its host path; the
     file is bind-mounted read-only into the container at
     `/run/istari/user_credentials.json`. The key is shown only once; if you
     lose it, generate a new one.

     It is only used at first start: `entrypoint.sh` runs `stari` inside
     the container authenticated as you, so that `stari key create-agent`
     can mint the agent's own key and register the agent. Do not put an
     agent's key here — the registry rejects agent-created agents with
     `401 "only human users can create agents"`.
   - **The agent's key:** generated automatically inside the container
     (`stari key generate`) and registered via
     `stari key create-agent --configure`. The private key never leaves
     the container's config volume; there is no agent credentials file on
     the host.

   Note access keys expire (default one year).

2. **Add your module**

   Create a directory under `cl_modules/` named after your module, containing
   at minimum:

   ```
   cl_modules/<your-module>/
     cl_module            # the module's executable entrypoint
     module_config.json   # maps function names to executables/args/env
     module_manifest.json # function schemas the platform validates against
   ```

   Plus any scripts/resources the module needs at runtime.

3. **Start the agent**

   ```
   docker compose up -d --build
   ```

4. **Verify it registered**

   ```
   docker compose logs -f
   ```

   Look for `Agent initialized` and `Registered agent as <id>`.

5. **Iterate**

   Edit files under `cl_modules/` on the host, then:

   ```
   docker compose restart
   ```

   The agent comes back up as the same registered identity with the updated
   module available — no rebuild needed unless you changed the Dockerfile
   itself (e.g. bumping `AGENT_VERSION`).

## Scaling to multiple agents

A single agent processes jobs strictly sequentially — claim, validate,
execute, upload, poll again — and most of that per-job time is orchestration
overhead, not actual module work. If you have a backlog of many jobs for the
same module, running several agents against that queue lets them work it in
parallel instead of one at a time.

`docker-compose.yml` has a second service for this, `cl-agent-replica`,
alongside the persistent `cl-agent` described above. Replicas are
deliberately ephemeral and disposable rather than long-lived:

- No fixed container name and no persistent identity volumes — each replica
  registers as a brand-new agent every time it starts. That's what makes it
  safe to run any number of them with Docker Compose's `--scale`; sharing a
  persistent identity volume across replicas would corrupt it.
- Same `.env`, `user_credentials.json` (or `USER_CREDENTIALS_PATH`), and
  `cl_modules/` as `cl-agent` — each replica generates its own access key
  and registers itself as an independent agent at startup (which is why
  `user_credentials.json` must be an admin *user's* key), and every replica
  sees the same module code with nothing copied per replica.
- Only safe for modules that don't depend on a per-machine/licensed tool,
  since replicas share the same host's resources and any local licenses.

Usage:

```
./scale-up.sh 10       # bring up 10 replica agents
                        # (or set REPLICA_COUNT in .env and run with no argument)
./scale-down.sh        # stop and remove all replica agents
```

Scaling replicas up or down never touches the persistent `cl-agent` service.

**Note:** replicas that crash or get torn down are not deregistered from the
platform — they remain as idle agent records. See Future Work.

## Future Work
  Will need a way to auto-register new functions with the Registry Service. The Agent currently works only with pre-registered modules that the Registry Service has already associated with this agent

## Future Vision
  Exploring way to quickly scale up identical agents on a single node to increase parallelization in Job execution. While developing a custom app making repeated module calls, it appears that module wait time could be dramatically reduced by horizontally scaling Agents able to execute the Job. Jobs are only processed by compatible Agents, meaning Agents that have OS, installed modules, and versions compatible with the Job. For Jobs not requiring external licenses, multiple Agents could theoretically be spun up to process a backlog of Jobs in parallel.

  **Update:** implemented — see "Scaling to multiple agents" above
  (`cl-agent-replica`, `scale-up.sh`/`scale-down.sh`). With the move to
  access keys, each replica now registers with its own key rather than a
  shared PAT, which sidesteps the old "is one PAT across many agents
  supported" question. Still open: whether replica agent records should be
  archived on teardown instead of left idle.

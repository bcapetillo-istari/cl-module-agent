#!/bin/bash
set -euo pipefail

: "${API_URL:?API_URL must be set}"

CONFIG_DIR=/root/.config/istari_digital
CONFIG_FILE=$CONFIG_DIR/istari_digital_config.yaml
# Keep the agent's key in the config volume so a rebuild never mints a new agent.
KEY_FILE=$CONFIG_DIR/istari_digital_credentials.json
# Your own access key (from Settings > Developer Settings > Keys), bind-mounted
# read-only by docker-compose. Used by the CLI to create the agent.
USER_KEY_FILE=/run/istari/user_credentials.json
mkdir -p "$CONFIG_DIR"

if [ ! -f "$USER_KEY_FILE" ]; then
    echo "ERROR: $USER_KEY_FILE not found." >&2
    echo "Generate an access key in Settings > Developer Settings > Keys," >&2
    echo "download the credentials JSON, and save it as user_credentials.json" >&2
    echo "next to docker-compose.yml, or point USER_CREDENTIALS_PATH in .env at it (see README)." >&2
    exit 1
fi

if ! grep -q 'istari_digital_api_url' "$CONFIG_FILE" 2>/dev/null; then
    echo "Configuring Istari CLI (Identity Service key auth)..."
    stari client init "$API_URL" --identity-service --credentials-file "$USER_KEY_FILE" -y
fi

# PATs are deprecated: register via an access key (ES384 keypair) instead of
# `stari agent init`. `--configure` writes the agent's identity-service config,
# so only run this once per identity — every `create-agent` run makes a brand
# new agent on the platform.
if ! grep -q 'istari_digital_agent_identity_service_secret_file' "$CONFIG_FILE"; then
    echo "Generating agent access key..."
    stari key generate --output "$KEY_FILE" --force
    echo "Creating agent on the platform..."
    stari key create-agent --key-file "$KEY_FILE" --configure --display-name "cl-agent-$(hostname)"
fi

# Configure agent config as per 301 tutorial
if ! grep -q '^agent:' "$CONFIG_FILE"; then
    echo 'agent:' >> "$CONFIG_FILE"
fi
if ! grep -q 'istari_digital_agent_headless_mode' "$CONFIG_FILE"; then
    sed -i '/^agent:/a\    istari_digital_agent_headless_mode: true' "$CONFIG_FILE"
fi
if ! grep -q '^default:' "$CONFIG_FILE"; then
    echo 'default: {}' >> "$CONFIG_FILE"
fi

# Bind-mounted module executables can lose the exec bit depending on host filesystem.
find /opt/local/istari_agent/istari_modules -mindepth 2 -maxdepth 2 -type f -name cl_module -exec chmod +x {} +

echo "Starting Istari Agent ${AGENT_VERSION}..."
exec "/opt/local/istari_agent/istari_agent_${AGENT_VERSION}"

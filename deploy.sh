#!/bin/bash
set -e

# ==============================================================================
# ERPNext Docker Deploy Script (Docker-Native / Baked Image Architecture)
# ==============================================================================
# Unlike local dev environments, this setup pulls custom apps directly from Git 
# during the `docker build` process. Therefore, ANY code change (Python, JS, 
# DocTypes) simply requires rebuilding the image to fetch the latest code, 
# then running migrate. No need to guess what files changed!
# ==============================================================================

IMAGE_NAME="frappe-custom"
SITE_NAME="vishv_erp_docker.localhost"
COMPOSE_FILE="docker-compose.yaml"

DATE_STR=$(date +'%Y-%m-%d-%H-%M')
IMAGE_TAG="v-${DATE_STR}"
FULL_IMAGE="${IMAGE_NAME}:${IMAGE_TAG}"

echo "╔════════════════════════════════════════════════════════════╗"
echo "║              ERPNext Master Deploy Script                  ║"
echo "╠════════════════════════════════════════════════════════════╣"
echo "║  Deploying New Version: ${IMAGE_TAG}                  ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo ""

# Display apps list that will be built into the image
echo "► Apps that will be included in this build (reading apps.json):"
grep "url" apps.json | awk -F '"' '{print "  - " $4}'
echo ""

echo "╔════════════════════════════════════════════════════════════╗"
echo "║                      Planned Actions                       ║"
echo "╠════════════════════════════════════════════════════════════╣"
echo "║  1. Rebuild Docker image (pulls latest code from Git)      ║"
echo "║  2. Update docker-compose.yaml with new image tag          ║"
echo "║  3. Restart all containers with the new image              ║"
echo "║  4. Run bench migrate (safely applies DB/DocType changes)  ║"
echo "║  5. Clear cache (forces browsers to load new CSS/JS)       ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo ""

read -p "Does this look correct? Proceed? (yes/no): " CONFIRM
echo ""

if [[ "$CONFIRM" != "yes" ]]; then
    echo "✘ Aborted by user. Nothing was changed."
    exit 0
fi

# 1. Build new Image
echo "► 1. Building Docker image: ${FULL_IMAGE}..."
APPS_JSON_BASE64=$(base64 -i apps.json)

# Using --no-cache for the builder stage ensures that 'git pull' fetches the newest 
# commits for your custom apps instead of using stale Docker layer cache.
docker build \
  --build-arg APPS_JSON_BASE64="${APPS_JSON_BASE64}" \
  --build-arg FRAPPE_BRANCH=version-16 \
  -t ${FULL_IMAGE} \
  -t ${IMAGE_NAME}:latest .

echo "✔ Image built successfully: ${FULL_IMAGE}"
echo ""

# 2. Update Compose
echo "► 2. Updating compose file to use new image..."
# Note: sed -i '' is required on macOS. On Linux it would just be sed -i
sed -i '' "s|image: ${IMAGE_NAME}:.*|image: ${FULL_IMAGE}|g" ${COMPOSE_FILE}
echo "✔ Compose file updated."
echo ""

# 3. Restart Containers
echo "► 3. Restarting containers..."
docker compose -f ${COMPOSE_FILE} up -d
echo "✔ Containers restarted with new code."
echo ""

# Give containers a few seconds to initialize
echo "► Waiting for backend to initialize..."
sleep 5

# 4. Bench Migrate
echo "► 4. Running database migrations (bench migrate)..."
docker compose -f ${COMPOSE_FILE} exec -T backend bench --site ${SITE_NAME} migrate
echo "✔ Migration complete."
echo ""

# 5. Clear Cache
echo "► 5. Clearing cache..."
docker compose -f ${COMPOSE_FILE} exec -T redis-cache redis-cli flushall
docker compose -f ${COMPOSE_FILE} exec -T backend bench --site ${SITE_NAME} clear-cache
echo "✔ Cache cleared."
echo ""

echo "╔════════════════════════════════════════════════════════════╗"
echo "║                  Deploy Complete ✔                         ║"
echo "╠════════════════════════════════════════════════════════════╣"
echo "║  Active Version : ${IMAGE_TAG}                        ║"
echo "║  Site           : http://localhost:8080                    ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo ""

docker compose ps

echo ""
echo "──────────────────────────────────────────────────────────────"
echo "OPTIONAL: Install a Brand New App"
echo "──────────────────────────────────────────────────────────────"
echo "If you added a new app to apps.json for the first time,"
echo "you must install it into the site database."
echo ""
echo "Here are the apps currently baked into this Docker image:"
echo "--------------------------------------------------------"
# bench --site <site> list-apps shows what's actually in Frappe's apps.txt
docker compose -f ${COMPOSE_FILE} exec -T backend cat sites/apps.txt 
echo "--------------------------------------------------------"
echo ""

read -p "Type the name of the new app to install (or press Enter to skip): " NEW_APP_NAME

if [ -n "$NEW_APP_NAME" ]; then
    echo "► Installing ${NEW_APP_NAME} on site ${SITE_NAME}..."
    docker compose -f ${COMPOSE_FILE} exec -T backend bench --site ${SITE_NAME} install-app ${NEW_APP_NAME}
    echo "✔ ${NEW_APP_NAME} successfully installed!"
    echo ""
fi

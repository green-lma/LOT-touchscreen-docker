#!/usr/bin/env bash
# Pre-warm the nginx IIIF tile cache by requesting every tile for every image.
#
# Usage: ./warm-cache.sh [PARALLEL]
#   PARALLEL  number of concurrent requests (default: 20)

set -euo pipefail

IIIF_BASE="http://localhost:8080/iiif"
IMAGES_DIR="/Volumes/fastdrive/LOT_Exhibition_2026/Touchscreen/StrapiTests/strapi-cms/public/uploads"
PARALLEL="${1:-20}"
URL_FILE=$(mktemp)

trap 'rm -f "$URL_FILE"' EXIT

# ceiling division: ceil(a / b)
ceildiv() { echo $(( ($1 + $2 - 1) / $2 )); }

echo "Scanning images in $IMAGES_DIR ..."
files=( "$IMAGES_DIR"/*.jp2 )
echo "Found ${#files[@]} images"
echo ""

total_tiles=0

for f in "${files[@]}"; do
    filename=$(basename "$f")
    info=$(curl -sf "$IIIF_BASE/$filename/info.json" 2>/dev/null) || {
        echo "  SKIP $filename (info.json failed)"
        continue
    }

    w=$(echo "$info" | jq '.width')
    h=$(echo "$info" | jq '.height')

    # Add info.json itself
    echo "$IIIF_BASE/$filename/info.json" >> "$URL_FILE"
    img_tiles=1

    # Read each tile spec
    while IFS= read -r tile_spec; do
        tw=$(echo "$tile_spec" | jq '.width')
        th=$(echo "$tile_spec" | jq '.height // .width')

        while IFS= read -r sf; do
            cols=$(ceildiv "$w" $(( tw * sf )) )
            rows=$(ceildiv "$h" $(( th * sf )) )

            for (( row=0; row<rows; row++ )); do
                for (( col=0; col<cols; col++ )); do
                    rx=$(( col * tw * sf ))
                    ry=$(( row * th * sf ))
                    rw=$(( tw * sf ))
                    rh=$(( th * sf ))
                    # Clamp to image bounds
                    (( rw > w - rx )) && rw=$(( w - rx ))
                    (( rh > h - ry )) && rh=$(( h - ry ))
                    sw=$(ceildiv "$rw" "$sf")
                    sh=$(ceildiv "$rh" "$sf")
                    echo "$IIIF_BASE/$filename/$rx,$ry,$rw,$rh/$sw,$sh/0/default.jpg" >> "$URL_FILE"
                    (( img_tiles++ ))
                done
            done
        done < <(echo "$tile_spec" | jq -r '.scaleFactors[]')
    done < <(echo "$info" | jq -c '.tiles[]')

    echo "  $filename: $img_tiles tiles (${w}x${h})"
    (( total_tiles += img_tiles ))
done

echo ""
echo "Total requests: $total_tiles"
echo "Warming cache with $PARALLEL parallel workers..."
echo ""

# Fetch all URLs in parallel, track progress via line count
xargs -P "$PARALLEL" -I{} \
    curl -sf -o /dev/null -w '%{http_code} %{url}\n' '{}' \
    < "$URL_FILE" | \
    awk -v total="$total_tiles" '
    BEGIN { hits=0; miss=0; err=0 }
    {
        n++
        if (n % 500 == 0 || n == total)
            printf "  %d/%d (%.0f%%)\n", n, total, (n/total)*100
    }
    END {
        printf "\nDone! %d requests completed.\n", n
    }'

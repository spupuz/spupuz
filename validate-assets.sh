#!/usr/bin/env bash
# spupuz repo asset validator and auto-fixer
# Validates SVG aria-labels and README project links; auto-fixes common issues

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$REPO_DIR"

errors=0
warnings=0
fixes_applied=0

echo "=== spupuz Repository Asset Validator ==="
echo ""

# 1. Check SVG aria-labels
echo "1. Checking SVG aria-labels..."
for svg in assets/*.svg; do
    [ -f "$svg" ] || continue
    basename_svg="$(basename "$svg")"
    has_aria=$(grep -c 'aria-label="[^"]*"' "$svg" || true)
    if [ "$has_aria" -eq 0 ]; then
        echo "  WARNING: $basename_svg - missing aria-label"
        # Auto-fix: add aria-label from filename (strip extension)
        label_name="$(basename "$svg" .svg)"
        # SECURITY: Escape label_name for safe use in sed replacement (prevent injection)
        # Escape backslashes first, then forward slashes, ampersands, and other sed special chars
        escaped_label="${label_name//\\/\\\\}"
        escaped_label="${escaped_label//\//\\/}"
        escaped_label="${escaped_label//&/\\&}"
        escaped_label="${escaped_label//|/\\|}"
        escaped_label="${escaped_label//\$/\\$}"
        # CI can disable auto-fixes so checks never mutate the working tree.
        if [ "${VALIDATE_NO_FIX:-0}" = "1" ]; then
            echo "  ERROR: $basename_svg - missing aria-label (auto-fix disabled)"
            errors=$((errors + 1))
        # Insert aria-label after the opening <svg tag, before other attributes
        elif sed -i "s|^<svg |<svg aria-label=\"$escaped_label\" |" "$svg"; then
            echo "  FIXED: Added aria-label to $basename_svg"
            fixes_applied=$((fixes_applied + 1))
        else
            echo "  FAILED: Could not add aria-label to $basename_svg"
            errors=$((errors + 1))
        fi
    else
        echo "  OK: $basename_svg - has aria-label"
    fi
done
echo ""

# 2. Check README for broken links
echo "2. Checking README links..."
if [ "${SKIP_LINK_CHECK:-0}" = "1" ]; then
    echo "  SKIP: Link checks disabled (SKIP_LINK_CHECK=1)"
elif [ -f README.md ]; then
    # Exclude the closing ")" of markdown links so the URL stays valid.
    # Bolt: probe endpoints concurrently instead of blocking on one curl round-trip at a
    # time. With 52 unique links this cuts the wall-clock wait from ~52 serialized
    # requests to ~52/jobs. LINK_CHECK_JOBS allows tuning for rate-limited hosts.
    check_url() {
        local url="$1"
        # Some endpoints reject HEAD (e.g. Cloudflare Workers return 405), so fall back to GET.
        # --connect-timeout bounds DNS/connect wait separately from the total budget so a
        # dead host fails fast instead of consuming the full 10s on both HEAD and GET.
        if ! curl --output /dev/null --silent --head --fail --connect-timeout 5 --max-time 10 "$url" 2>/dev/null \
            && ! curl --output /dev/null --silent --fail --connect-timeout 5 --max-time 10 "$url" 2>/dev/null; then
            printf '%s\n' "$url"
        fi
    }
    export -f check_url
    # -r keeps an empty link list safe; sed reads the whole stream so workers never die on SIGPIPE (pipefail).
    broken_links=$(grep -oP 'https?://[^\s<>"\)]+' README.md 2>/dev/null | sort -u \
        | xargs -r -P "${LINK_CHECK_JOBS:-8}" -n 1 bash -c 'check_url "$1"' _ \
        | sed -n '1,5p')
    if [ -n "$broken_links" ]; then
        echo "  WARNING: Found potentially broken links:"
        echo "$broken_links"
        errors=$((errors + 1))
    else
        echo "  OK: No broken links found (or all reachable)"
    fi
else
    echo "  SKIP: No README.md found"
fi
echo ""

# 3. Check for project entries in README without corresponding assets
echo "3. Checking project-avatar consistency..."
if [ -f README.md ]; then
    project_count=$(grep -c 'https://raw.githubusercontent.com/spupuz/spupuz/main/assets/' README.md || true)
    asset_count=$(ls assets/*.svg 2>/dev/null | wc -l)
    echo "  README project references: $project_count"
    echo "  SVG assets found: $asset_count"
    if [ "$project_count" -gt 0 ] && [ "$asset_count" -lt "$project_count" ]; then
        echo "  INFO: More project refs than SVG assets - may need new assets"
    fi
fi
echo ""

# 4. Validate all SVG references in README exist as files
echo "4. Validating README SVG references against assets..."
if [ -f README.md ]; then
    missing_assets=0
    for url in $(grep -oP 'https://raw.githubusercontent.com/spupuz/spupuz/main/assets/[^")]+' README.md | sed 's|.*/||' | sort -u); do
        if [ ! -f "assets/$url" ]; then
            echo "  MISSING: $url referenced in README but not found in assets/"
            missing_assets=$((missing_assets + 1))
        fi
    done
    if [ "$missing_assets" -eq 0 ]; then
        echo "  OK: All SVG references in README have corresponding asset files"
    else
        errors=$((errors + missing_assets))
    fi
else
    echo "  SKIP: No README.md found"
fi
echo ""

# 5. Check for duplicate SVG references in README
echo "5. Checking for duplicate SVG references in README..."
if [ -f README.md ]; then
    duplicate_count=0
    for url in $(grep -oP 'https://raw.githubusercontent.com/spupuz/spupuz/main/assets/[^")]+' README.md | sed 's|.*/||' | sort | uniq -d); do
        echo "  WARNING: $url referenced multiple times in README (may be intentional)"
        duplicate_count=$((duplicate_count + 1))
    done
    if [ "$duplicate_count" -eq 0 ]; then
        echo "  OK: No duplicate SVG references found"
    else
        warnings=$((warnings + duplicate_count))
    fi
else
    echo "  SKIP: No README.md found"
fi
echo ""

# 6. Check SVG content safety (no script/injection)
echo "6. Checking SVG content safety..."
unsafe=0
for svg in assets/*.svg; do
    [ -f "$svg" ] || continue
    if grep -qiE '<script|on[a-z]+[[:space:]]*=|javascript:' "$svg"; then
        echo "  UNSAFE: $svg contains script/event-handler/javascript: content"
        unsafe=$((unsafe + 1))
    fi
done
if [ "$unsafe" -eq 0 ]; then
    echo "  OK: No unsafe SVG content found"
else
    errors=$((errors + unsafe))
fi
echo ""

echo "=== Summary ==="
echo "Fixes applied: $fixes_applied"
echo "Errors: $errors"
echo "Warnings: $warnings"

if [ "$errors" -eq 0 ]; then
    echo "All checks passed!"
    exit 0
else
    echo "Some issues found - review above"
    exit 1
fi
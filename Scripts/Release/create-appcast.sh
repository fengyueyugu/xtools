#!/bin/bash
# Generate & sign Sparkle 2 appcast XML for a verified release ZIP (UP-08).
set -euo pipefail

zip_path="${1:?Usage: create-appcast.sh <XTools-<build>.zip> <version> <build> <feed_base_url> <out_appcast.xml>}"
version="${2:?Missing shortVersionString}"
build_num="${3:?Missing CFBundleVersion}"
base_url="${4:?Missing HTTPS base URL}"
out_xml="${5:?Missing output appcast.xml path}"

[[ "$base_url" == https://* ]] || { echo "ERROR: Enclosure base URL must be HTTPS." >&2; exit 1; }
[[ "$build_num" =~ ^[0-9]+$ ]] || { echo "ERROR: CFBundleVersion must be integer." >&2; exit 1; }
[[ -f "$zip_path" ]] || { echo "ERROR: Archive not found: $zip_path" >&2; exit 1; }

file_name=$(basename "$zip_path")
length=$(/usr/bin/stat -f %z "$zip_path")
enclosure_url="${base_url%/}/${file_name}"
pub_date=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")

# Use Sparkle's sign_update if available, else accept pre-signed env override for isolated fixture tests
ed_sig="${XTOOLS_ED_SIGNATURE:-}"
if [[ -z "$ed_sig" ]]; then
  if command -v sign_update >/dev/null 2>&1; then
    ed_sig=$(sign_update -p "$zip_path")
  else
    echo "ERROR: sign_update not found and XTOOLS_ED_SIGNATURE not provided." >&2
    exit 1
  fi
fi

mkdir -p "$(dirname "$out_xml")"
cat > "$out_xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>XTools 更新通道</title>
    <link>${base_url%/}/appcast.xml</link>
    <description>XTools 正式版在线更新索引</description>
    <language>zh-CN</language>
    <item>
      <title>XTools ${version}</title>
      <pubDate>${pub_date}</pubDate>
      <sparkle:version>${build_num}</sparkle:version>
      <sparkle:shortVersionString>${version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0.0</sparkle:minimumSystemVersion>
      <enclosure url="${enclosure_url}" length="${length}" type="application/octet-stream" sparkle:edSignature="${ed_sig}" />
    </item>
  </channel>
</rss>
XML
echo "Generated appcast: $out_xml (version=$version build=$build_num length=$length)"

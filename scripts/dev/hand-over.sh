#!/bin/zsh
# For a Mac that had viebView before it was released: puts the sign-ins of the app with the old identifier into one keychain entry, so that the
# released app can take them along with a single question (Mac/FormerApp.swift). Run it once, before the released app starts for the first time.
#
#   scripts/dev/hand-over.sh            put them together
#   scripts/dev/hand-over.sh --forget   delete that one entry again, once the new app is signed in
#
# Has to be signed like the old app was, with the certificate for development on this Mac: only then does macOS hand them out without a question.
set -euo pipefail
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
IDENTITY="$(security find-identity -v -p codesigning | grep 'Apple Development' | head -1 | awk '{print $2}' || true)"
[[ -n "$IDENTITY" ]] || { echo "✗ No Apple Development certificate on this Mac"; exit 1; }
cat > "$WORK/hand-over.swift" <<'SWIFT'
import Foundation
import Security
let service = CommandLine.arguments[1], entry = "hand-over"
let one: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: entry]
if CommandLine.arguments.contains("--forget") {
    print(SecItemDelete(one as CFDictionary) == errSecSuccess ? "✓ Deleted" : "Nothing to delete"); exit(0)
}
var found: CFTypeRef?
SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true] as CFDictionary, &found)
var all: [String: String] = [:], missed = 0
for item in found as? [[CFString: Any]] ?? [] {
    guard let account = item[kSecAttrAccount] as? String, account != entry else { continue }
    var data: CFTypeRef?
    let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecReturnData: true] as CFDictionary, &data)
    if status == errSecSuccess, let data = data as? Data, let text = String(data: data, encoding: .utf8) { all[account] = text } else { missed += 1 }
}
guard !all.isEmpty else { print("✗ Nothing found"); exit(1) }
SecItemDelete(one as CFDictionary)
var new = one
new[kSecValueData] = try! JSONEncoder().encode(all)
guard SecItemAdd(new as CFDictionary, nil) == errSecSuccess else { print("✗ Couldn't write the entry"); exit(1) }
print("✓ \(all.count) put together" + (missed > 0 ? ", \(missed) not readable" : ""))
SWIFT
xcrun swiftc -o "$WORK/hand-over" "$WORK/hand-over.swift"
SERVICE="${VIEBVIEW_FORMER_ID:-app.glassfin.GlassFin}"
codesign --force --sign "$IDENTITY" -i "$SERVICE" "$WORK/hand-over" 2>/dev/null
"$WORK/hand-over" "$SERVICE" "$@"

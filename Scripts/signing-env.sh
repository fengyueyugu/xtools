# Source once per build; all nested components inherit the same signing identity.
signing_dir="$HOME/Library/Application Support/XTools/Signing"
if [[ -z "${CODE_SIGN_IDENTITY:-}" && -f "$signing_dir/identity.json" ]]; then
    CODE_SIGN_IDENTITY=$(python3 Scripts/local-signing.py prepare)
    XTOOLS_SIGN_KEYCHAIN="$signing_dir/local-signing.keychain-db"
    export CODE_SIGN_IDENTITY XTOOLS_SIGN_KEYCHAIN
fi

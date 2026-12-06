#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
check_dir=$(mktemp -d /tmp/danxi-identity-cancellation.XXXXXX)
trap 'rm -rf "$check_dir"' EXIT
python3 - "$check_dir/IdentityBroker.swift" <<'PY'
from pathlib import Path
import sys
source = Path('CampusIntegration/Sources/CampusIntegration/IdentityBroker.swift').read_text()
# Compile the real broker, replacing only imports unavailable in this macOS
# harness. Fixtures provide credentials and UIS responses; no network is used.
source = '\n'.join(line for line in source.splitlines() if not line.startswith('import '))
Path(sys.argv[1]).write_text('import Foundation\nimport Combine\n' + source + '\n')
PY
xcrun swiftc -parse-as-library "$check_dir/IdentityBroker.swift" \
 Utils/App/NetworkDiagnostics.swift Research/IdentityCancellationRegression/Regression.swift -o "$check_dir/check"
"$check_dir/check"

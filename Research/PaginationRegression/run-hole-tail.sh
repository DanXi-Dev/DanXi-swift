#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
check_dir=$(mktemp -d /tmp/danxi-hole-tail.XXXXXX)
trap 'rm -rf "$check_dir"' EXIT
# Extract the production loading section verbatim, supplying only surrounding
# state and an in-process API. No copied pagination implementation.
python3 - "$check_dir/HoleTailModel.swift" <<'PY'
from pathlib import Path
import sys
s=Path('DanXiUI/Forum/Model/HoleModel.swift').read_text()
section=s.split('    // MARK: - Floor Loading\n')[1].split('    // MARK: - Floor Filtering')[0]
Path(sys.argv[1]).write_text('''import Foundation
import Combine
@MainActor final class HoleTailModel: ObservableObject {
    var hole = Hole(id: 1)
    @Published var floors: [FloorPresentation] = []
    var filteredFloors: [FloorPresentation] { floors }
'''+section+'\n}\n')
PY
xcrun swiftc -parse-as-library "$check_dir/HoleTailModel.swift" \
 DanXiUI/Forum/Model/ForumPaginationError.swift Research/PaginationRegression/HoleTail.swift -o "$check_dir/check"
"$check_dir/check"

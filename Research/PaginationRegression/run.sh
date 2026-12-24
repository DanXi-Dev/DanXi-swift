#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
check_dir=$(mktemp -d /tmp/danxi-pagination-regression.XXXXXX)
trap 'rm -rf "$check_dir"' EXIT
# Compile the actual production model with an in-process ForumAPI fixture.
sed -n '/^extension ForumSettings/,$p' DanXiUI/Forum/Model/ForumSettings.swift > "$check_dir/ForumSettingsFilter.swift"
sed '/^import DanXiKit$/d' DanXiUI/Forum/Model/BrowseModel.swift > "$check_dir/BrowseModel.swift"
xcrun swiftc -parse-as-library "$check_dir/ForumSettingsFilter.swift" \
  "$check_dir/BrowseModel.swift" \
  DanXiUI/Forum/Model/ForumPaginationError.swift \
  'View Utils/Async/CollectionLoader.swift' Research/PaginationRegression/main.swift \
  -o "$check_dir/regression"
"$check_dir/regression"

# Copyright 2025 VDURA Inc.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Purpose:
# Print the targets of the Makefile for `make help`, grouped by section, with the steps of a target as a tree.
#
# Usage:
#   awk -v bold=... -v blue=... -v reset=... -f scripts/make-help.awk Makefile
#
# In the Makefile:
#   ## [Section]            starts a section
#   target: ## Text         a target
#   step: ##> Text          a step of the target above it; the steps follow their target directly

/^## / {
    kind[++n] = "section"
    text[n] = substr($0, 4)
    next
}

/^[a-zA-Z0-9_-]+:.*##> / {
    kind[++n] = "step"
    name[n] = $0; sub(/:.*/, "", name[n])
    text[n] = $0; sub(/^.*##> /, "", text[n])
    next
}

/^[a-zA-Z0-9_-]+:.*## / {
    kind[++n] = "target"
    name[n] = $0; sub(/:.*/, "", name[n])
    text[n] = $0; sub(/^.*## /, "", text[n])
}

END {
    for (i = 1; i <= n; i++) {
        if (kind[i] == "section") {
            printf "\n  %s%s%s\n", bold, text[i], reset
        } else if (kind[i] == "target") {
            printf "    %s%-40s%s %s\n", blue, name[i], reset, text[i]
        } else {
            # The tree characters take several bytes each, so they are printed apart from the padded name.
            branch = (kind[i + 1] == "step") ? "├── " : "└── "
            printf "      %s%s%-34s%s %s\n", branch, blue, name[i], reset, text[i]
        }
    }
}

#!/bin/bash
set -e
cd "$(dirname "$0")"
export PATH="/c/ProgramData/chocolatey/bin:$PATH"

echo "=== Building combined SMB + Bad Apple ROM ==="
python build_combined.py

echo ""
ls -la badapple.nes

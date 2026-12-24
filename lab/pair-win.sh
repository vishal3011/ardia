set -uo pipefail
out=$PWD/target/pair; mkdir -p "$out"; T=$(cygpath -u "$RUNNER_TEMP"); D=$(cygpath -u "$AGENT_DOWNLOADS"); v=0.2.53; u=https://github.com/ardia-browser/ardia/releases/download/v$v
(cd "$T" && curl -fsSL --retry 3 -O "$u/Ardia-$v-windows-x64-setup.exe" && curl -fsSL --retry 3 -O "$u/Ardia-$v-windows-x64-setup.exe.sha256" && sha256sum -c "Ardia-$v-windows-x64-setup.exe.sha256") & get=$!
tar -xzf "$(find "$D" -name artifact.tgz | head -1)" -C "$T"; main=$(find "$T" -name ardia_app_host.dll | head -1); echo "STEP main app $(sha256sum "$main" | cut -c1-12)"
git fetch -q --depth 1 origin tag v$v && git worktree add -q --detach "$T/src" v$v || exit 1
(cd "$T/src" && git log --oneline -1 && CARGO_INCREMENTAL=0 cargo build --locked --profile ci-package -p ardia-app-host --target x86_64-pc-windows-msvc) > "$out/build.log" 2>&1; b=$?; echo "STEP build v$v $b"; head -1 "$out/build.log"; [ $b = 0 ] || { grep -A12 "^error" "$out/build.log" | head -40; exit 1; }
old=$(find "$T/src/target" "$PWD/target" "${CARGO_TARGET_DIR:-$T/none}" -path '*ci-package/ardia_app_host.dll' 2>/dev/null | head -1); echo "STEP old app $old $(sha256sum "$old" | cut -c1-12)"; cp "$old" "$out/app-0.2.53.dll"; wait $get || exit 1
cat > "$T/copies.ps1" <<PS
\$ErrorActionPreference='Stop'
\$r = Start-Process "\$env:RUNNER_TEMP\\Ardia-$v-windows-x64-setup.exe" -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/CURRENTUSER','/NOICONS',"/DIR=\$env:RUNNER_TEMP\\ardia" -Wait -PassThru; "installer \$(\$r.ExitCode)"
. scripts/windows/gpui-layout.ps1
foreach (\$s in 'published','ci0253','cimain') { New-GpuiTestCopy "\$env:RUNNER_TEMP\\ardia" "\$env:RUNNER_TEMP\\\$s" }
foreach (\$s in 'ci0253','cimain') { Remove-Item "\$env:RUNNER_TEMP\\\$s\\ArdiaApp.dll" }
Copy-Item '$(cygpath -w "$old")' "\$env:RUNNER_TEMP\\ci0253\\ArdiaApp.dll"
Copy-Item '$(cygpath -w "$main")' "\$env:RUNNER_TEMP\\cimain\\ArdiaApp.dll"
PS
powershell -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$T/copies.ps1")"; echo "STEP copies $?"
for side in published ci0253 cimain; do echo "STEP $side app $(sha256sum "$T/$side/ArdiaApp.dll" | cut -c1-12) engine $(sha256sum "$T/$side/chrome.dll" | cut -c1-12) lists $(find "$T/$side/Resources/Extensions" -type f | wc -l)"; done
go() { SIDE=$1 LOAD=$2 timeout 500 python lab/late6.py "$(cygpath -w "$T/$1")" "$(cygpath -w "$T/out-$1")" "$3" 2>&1; }
for side in ci0253 cimain published; do go $side 1 0; done
for turn in 1 2 3 4 5 6 7 8; do for side in ci0253 cimain; do go $side 1 1; done; done
for turn in 1 2 3; do go published 1 1; done
for side in ci0253 cimain; do go $side 0 1; done
exit 0

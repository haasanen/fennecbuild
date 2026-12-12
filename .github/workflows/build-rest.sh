#!/bin/bash
#
#    Fennec build scripts
#    Copyright (C) 2020-2024  Matías Zúñiga, Andrew Nayenko, Tavi
#
#    This program is free software: you can redistribute it and/or modify
#    it under the terms of the GNU Affero General Public License as
#    published by the Free Software Foundation, either version 3 or
#    (at your option) any later version.
#
#    This program is distributed in the hope that it will be useful,
#    but WITHOUT ANY WARRANTY; without even the implied warranty of
#    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#    GNU Affero General Public License for more details.
#
#    You should have received a copy of the GNU Affero General Public License
#    along with this program.  If not, see <https://www.gnu.org/licenses/>.
#
# Phase 3: microG libs + Glean + Gecko + Fenix (the long tail after the two
# toolchain phases). LLVM/WASI are already built (or restored from cache) by
# build-llvm.sh / build-wasi.sh.
#
# STAGES: whitespace-separated subset of
#   cbor glean glean_as gecko gecko_build gecko_package gecko_gv
#   ac_fetch150 appservices upush ac fenix
# selects which blocks run (CI runs one slice per step so a shared-runner
# recycle can be survived: each completed slice checkpoints its caches, and
# the retry re-runs earlier slices as up-to-date no-ops). Unset STAGES runs
# everything — the local / F-Droid path is unchanged.
# 'gecko' still runs all three gecko sub-stages (so the local path and any
# STAGES='gecko' caller are unchanged); CI runs gecko_build once per mach-
# build tier (MACH_BUILD_TARGETS) as separate workflow steps and checkpoints
# between them — a runner reclaimed mid-gecko then resumes at the next step
# (or, after a tier completes, from the cached finished state). Sub-stages
# assume their predecessors completed —
# their state arrives via the checkpoint caches restored at job start:
# gecko_package needs mach build's obj/, gecko_gv needs the packaged gecko.
set -e
# mach is a Python process: its stdout is block-buffered (8 KB) when piped
# (runner console capture), so on a mid-build SIGTERM the last unflushed
# chunk — potentially the final errors — is lost. PYTHONUNBUFFERED makes it
# write every line the moment it is produced.
export PYTHONUNBUFFERED=1
source "$(dirname "$0")/../../paths.sh"

# $patches in paths.sh is the *sourcing* script's dir (dirname of $0), so from
# this file in .github/workflows/ it points here, not the repo root. The
# locales list lives at the repo root; resolve it explicitly so gecko_package /
# gecko_gv work no matter which sub-stage is invoked.
root="$(cd "$(dirname "$0")/../.." && pwd)"

STAGES="${STAGES:-all}"
run_stage() {
    # "all" (or unset) runs everything — the local / F-Droid path.
    [ "$STAGES" = "all" ] && return 0
    case " $STAGES " in
        *" $1 "*) return 0 ;;
        *) echo "build-rest.sh: skipping stage '$1' (STAGES='$STAGES')"; return 1 ;;
    esac
}

# A published-to-mavenLocal artefact is the durable record that a publish
# stage COMPLETED (the .pom is written last by maven-publish, so an
# interrupted publish leaves it missing and the check fails open -> rebuild).
# If the artefacts are already in ~/.m2 (restored from the deps cache), the
# stage's finished output exists and the build is skipped — we never rebuild
# the same thing when nothing changed.
M2="$HOME/.m2/repository"

glean_published() {  # $1 = version dir. From 162 on the two stages build
                     # DIFFERENT tags again: firefox pins glean 71.2.0
                     # (libs.versions.toml) while A-S v162.0 pins 71.0.0 —
                     # glean stage = 71.2.0, glean_as stage = 71.0.0.
                     # (161 era: both 71.0.0; 160 era: 70.3.0/70.0.0.)
    local V="$1"
    [ -f "$M2/org/mozilla/telemetry/glean/$V/glean-$V.aar" ] || return 1
    [ -f "$M2/org/mozilla/telemetry/glean-native/$V/glean-native-$V.aar" ] || return 1
    [ -f "$M2/org/mozilla/telemetry/glean-native-forUnitTests/$V/glean-native-forUnitTests-$V.jar" ] || return 1
    [ -f "$M2/org/mozilla/telemetry/glean-gradle-plugin/$V/glean-gradle-plugin-$V.jar" ] || return 1
    [ -f "$M2/org/mozilla/telemetry/glean/$V/glean-$V.pom" ] || return 1
    [ -f "$M2/org/mozilla/telemetry/glean-gradle-plugin/$V/glean-gradle-plugin-$V.pom" ] || return 1
    return 0
}

# Build microG libraries
# (removed: GmsCore is no longer cloned or built — the CTAP2 in-process
# stack replaced the play-services-fido client binding, and gms-free.patch
# dropped the last org.microg consumers. The CBOR codec the stack needs is
# published by the 'cbor' stage below.)
if run_stage cbor; then
if [ -f "$M2/com/upokecenter/cbor/4.5.6/cbor-4.5.6.pom" ]; then
    echo "cbor: com.upokecenter:cbor already in ~/.m2 — skipping publish"
else
bash "$(dirname "$0")/publish-cbor-mavenlocal.sh"
fi
fi

# Stage microG play-services-tasks/basement + base/auth-blockstore
# (mavenCentral 0.3.14.250932). Needed since the 160 liberate chain: the AC
# lib/integrity-googleplay module and fenix compile against org.microg.gms
# play-services-tasks (toml version.ref microg, retargeted by gms-free.patch).
# 161 adds AC lib/installation-blockstore, whose retargeted deps
# play-services-base + play-services-auth-blockstore (a-c-liberate@161) must
# also be present — check all FOUR in ~/.m2, so a 160-era deps-cache restore
# (tasks+basement only) cannot skip the stage with the new artefacts missing.
if run_stage microg; then
if [ -f "$M2/org/microg/gms/play-services-tasks/0.3.14.250932/play-services-tasks-0.3.14.250932.pom" ] && [ -f "$M2/org/microg/gms/play-services-basement/0.3.14.250932/play-services-basement-0.3.14.250932.pom" ] && [ -f "$M2/org/microg/gms/play-services-base/0.3.14.250932/play-services-base-0.3.14.250932.pom" ] && [ -f "$M2/org/microg/gms/play-services-auth-blockstore/0.3.14.250932/play-services-auth-blockstore-0.3.14.250932.pom" ]; then
    echo "microg: artefacts already in ~/.m2 — skipping stage"
else
bash "$(dirname "$0")/publish-microg-mavenlocal.sh"
fi
fi

if run_stage glean; then
if glean_published 71.2.0; then
    echo "glean: all artefacts already in ~/.m2 (71.2.0) — skipping build"
else
pushd "$glean"
export TARGET_CFLAGS=-DNDEBUG
gradle publishToMavenLocal
popd
fi
fi

if run_stage glean_as; then
if glean_published 71.0.0; then
    echo "glean_as: all artefacts already in ~/.m2 (71.0.0) — skipping build"
else
pushd "$glean_as"
# (inherits TARGET_CFLAGS from the glean stage; re-set so this stage is also
# runnable on its own)
export TARGET_CFLAGS=-DNDEBUG
gradle publishToMavenLocal
popd
fi
fi

if run_stage gecko || run_stage gecko_build; then
pushd "$mozilla_release"
# MACH_BUILD_TARGETS: run ONE logical mach-build tier (pre-export, export,
# pre-compile, binaries, faster) instead of the full build — the workflow
# runs the tiers as separate steps, each to completion. Unset = full build
# (local / F-Droid path unchanged).
# MACH_BUILD_JOBS: parallelism for this tier (mach build -jN). N=1 serializes
# rust codegen — the CARGO_BUILD_JOBS env var alone does NOT, because make
# hands cargo its jobserver when running with -j>1 and cargo uses that
# (see config/makefiles/rust.mk: only a literal -j1 in MAKEFLAGS forces
# one cargo job). Set by CI while we measure the memory peak.
./mach build ${MACH_BUILD_TARGETS:-} ${MACH_BUILD_JOBS:+-j${MACH_BUILD_JOBS}}
popd
fi

if run_stage gecko || run_stage gecko_package; then
pushd "$mozilla_release"
./mach package
read -ra locales < "$root/locales"
./mach package-multi-locale --locales "${locales[@]}"
popd
fi

if run_stage gecko || run_stage gecko_gv; then
pushd "$mozilla_release"
# locales list re-read so this sub-stage is runnable on its own (same file
# the gecko_package sub-stage consumed).
read -ra locales < "$root/locales"
MOZ_CHROME_MULTILOCALE=${locales[*]}
export MOZ_CHROME_MULTILOCALE
gradle -x javadocRelease :geckoview:publishReleasePublicationToMavenLocal
popd
fi

if run_stage ac_fetch150; then
pushd "$android_components"
# Viaduct from A-S requires concept-fetch 150.0.3 built with compileSdk 36.1.
# Build such a copy of the concept-fetch module from the current A-C source
echo 150.0.3 > ../version.txt
# Set BOTH major and minor explicitly: 157-era .config.yml had minor 1
# (major-only sed yielded 36.1), 158-era has minor 2 (would yield the
# non-existent platforms;android-36.2). Pin the pair deterministically.
sed -i -e 's/^compileSdkMajorVersion:.*/compileSdkMajorVersion: 36/' -e 's/^compileSdkMinorVersion:.*/compileSdkMinorVersion: 1/' .config.yml
gradle :components:concept-fetch:publishToMavenLocal
git checkout .config.yml ../version.txt
# Required by UnifiedPush (keep exactly where upstream had it: before
# application-services and UnifiedPushAC are built)
gradle :components:{concept-base,concept-fetch,support-base,ui-icons}:publishToMavenLocal
popd
fi

if run_stage appservices; then
pushd "$application_services"
export ANDROID_NDK_ROOT="$ANDROID_NDK"
export SQLCIPHER_LIB_DIR="$application_services/libs/desktop/linux-x86-64/sqlcipher/lib"
export SQLCIPHER_INCLUDE_DIR="$application_services/libs/desktop/linux-x86-64/sqlcipher/include"
export NSS_DIR="$application_services/libs/desktop/linux-x86-64/nss"
export NSS_STATIC=1
./libs/verify-desktop-environment.sh
# AC v162 raised the android env-verify JDK gate to exactly 25.0
# (libs/verify-android-ci-environment.sh compares $JAVA_HOME/bin/java -version
# against 25.0) — the same Temurin 25.0.5+8 that m-c 162 and AC's own wrapper
# (Gradle 9.9.1) pin. The gradle shim only swaps JAVA_HOME around gradle
# invocations, so this direct call must carry JDK 25 itself. ac_fetch150 in
# the same p3c step always ran a 9.x gradle first (installs the JDK); the
# guard covers standalone stage resumes on a fresh runner.
J25="/opt/jdk-versions/jdk-25.0.5+8"
[ -x "$J25/bin/javac" ] || gradle --version >/dev/null
JAVA_HOME="$J25" ./libs/verify-android-environment.sh
# GitHub Actions sets CI=true, and upstream's verify-android-ci-environment.sh
# only builds the android NSS when CI is UNSET (F-Droid's CI downloads
# prebuilt android libs instead). Building from source here, so do the build
# the verify script skips: the standard `build-all.sh android` command, which
# is a no-op for any arch whose libs/android/<abi>/nss dir already exists.
# The megazord links this for arm64 (Fennec is single-ABI arm64-v8a).
if [ ! -d "$application_services/libs/android/arm64-v8a/nss" ]; then
  echo "=== building android NSS (verify script skipped it under CI) ==="
  pushd "$application_services/libs"
  ./build-all.sh android
  popd
fi
gradle publishToMavenLocal
popd
fi

if run_stage upush; then
pushd "$unifiedpush_ac"
gradle publishToMavenLocal
popd
fi

if run_stage ac; then
pushd "$android_components"
gradle publishToMavenLocal
popd
fi

if run_stage fenix; then
pushd "$fenix"
gradle assembleRelease
popd
fi
echo "build-rest.sh: phase complete (STAGES='${STAGES:-all}')"

#!/bin/sh
# Copyright (c) 2026 haasanen
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Version-aware gradle shim, mirroring how F-Droid's build service runs
# gradle for fennecbuild: it reads the CURRENT project's own
# gradle/wrapper/gradle-wrapper.properties and uses that project's pinned
# Gradle version, falling back to 9.7.0 for in-tree projects without a
# wrapper (geckoview/fenix inside mozilla-central).
#
# Pinned versions observed in the repos this build uses:
#   gmscore (v0.3.16.252432)      -> 8.13
#   glean (v70.x)                 -> 8.14.3
#   application-services (v158.0) -> 8.14.3
#   in-tree geckoview/fenix       -> 9.7.1 (default)
#
# A single global 9.7.0 does NOT work: gmscore's Android Gradle Plugin
# relies on org.gradle.api.problems.internal.InternalProblems, a Gradle
# internal API removed in Gradle 9.6.0.

VROOT=/opt/gradle-versions
PROP="$(pwd)/gradle/wrapper/gradle-wrapper.properties"
V=""
[ -f "$PROP" ] && V=$(sed -n 's/.*gradle-\([0-9][0-9.]*\)-[a-z]*\.zip/\1/p' "$PROP" | head -1)
V="${V:-9.7.1}"
# javac selection per project gradle major (2026-12-11): the m-c 162-era convention
# plugin (mobile/android/gradle/plugins/conventions/.../ProjectPlugin.kt) adds
# -Xlint:-dangling-doc-comments to EVERY AGP JavaCompile unconditionally (AGP
# BuildConfig-generation workaround, issuetracker 567587949); that lint option
# only exists from JDK 23 and javac 17 fails the compile with "invalid flag".
# Run Gradle 9.x projects (in-tree AC/fenix, wrapper 9.9.1) on the exact
# Temurin 25.0.5+8 that m-c 162's mozboot pins (JAVA_VERSION_MAJOR/... in
# python/mozboot/mozboot/android.py). 8.x projects (gmscore 8.13, glean/
# application-services 8.14.3) keep the outer JDK-17: Gradle 8.x cannot run
# its daemon on JDK 25.
case "$V" in
  9.*)
    J25="/opt/jdk-versions/jdk-25.0.5+8"
    if [ ! -x "$J25/bin/javac" ]; then
        echo "gradle wrapper: installing temurin-25.0.5+8 (javac>=23 required by 162 AGP lint flags)" >&2
        JB="https://github.com/adoptium/temurin25-binaries/releases/download/jdk-25.0.5%2B8"
        curl -fsSL "$JB/OpenJDK25U-jdk_x64_linux_hotspot_25.0.5_8.tar.gz" -o /tmp/j25.tgz
        curl -fsSL "$JB/OpenJDK25U-jdk_x64_linux_hotspot_25.0.5_8.tar.gz.sha256.txt" -o /tmp/j25.tgz.sha
        echo "$(awk '{print $1}' /tmp/j25.tgz.sha)  /tmp/j25.tgz" | sha256sum -c -
        sudo mkdir -p "$J25"
        sudo tar -xzf /tmp/j25.tgz -C "$J25" --strip-components=1
        rm -f /tmp/j25.tgz /tmp/j25.tgz.sha
    fi
    export JAVA_HOME="$J25"
    ;;
esac
G="$VROOT/gradle-$V/bin/gradle"
if [ ! -x "$G" ]; then
    echo "gradle wrapper: installing gradle-$V" >&2
    curl -fsSL "https://services.gradle.org/distributions/gradle-$V-bin.zip" -o "/tmp/g-$V.zip"
    curl -fsSL "https://services.gradle.org/distributions/gradle-$V-bin.zip.sha256" -o "/tmp/g-$V.zip.sha256"
    echo "$(cat /tmp/g-$V.zip.sha256)  /tmp/g-$V.zip" | sha256sum -c -
    sudo mkdir -p "$VROOT"
    sudo unzip -q "/tmp/g-$V.zip" -d "$VROOT"
    rm -f "/tmp/g-$V.zip" "/tmp/g-$V.zip.sha256"
fi
# CI javac-lint init script (installed to $RUNNER_TEMP by the release
# workflow's step 6; absent on local/F-Droid paths -> the empty/missing
# guard below makes this shim byte-identical to before). See
# ci-javac-lint.gradle for why. -I is harmless for non-build invocations
# (--version/--stop): the script only registers configuration hooks.
INIT="${RUNNER_TEMP:-}/ci-javac-lint.gradle"
if [ -f "$INIT" ]; then
    exec "$G" -I "$INIT" "$@"
fi
exec "$G" "$@"

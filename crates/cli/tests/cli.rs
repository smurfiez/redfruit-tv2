// SPDX-License-Identifier: GPL-3.0-only
//! Offline CLI tests: argument handling only, never the network.

use assert_cmd::Command;
use predicates::prelude::*;

fn cli() -> Command {
    Command::cargo_bin("hongguo-cli").expect("hongguo-cli binary")
}

#[test]
fn help_lists_subcommands() {
    cli()
        .arg("--help")
        .assert()
        .success()
        .stdout(predicate::str::contains("resolve"))
        .stdout(predicate::str::contains("home"))
        .stdout(predicate::str::contains("search"))
        .stdout(predicate::str::contains("detail"));

    cli()
        .assert()
        .success()
        .stdout(predicate::str::contains("COMMANDS"));
}

#[test]
fn non_numeric_video_id_exits_nonzero_without_network() {
    cli()
        .args(["resolve", "not-a-number"])
        .assert()
        .failure()
        .code(2)
        .stderr(predicate::str::contains("must be numeric"));

    cli()
        .args(["detail", "../etc/passwd"])
        .assert()
        .failure()
        .code(2)
        .stderr(predicate::str::contains("must be numeric"));
}

#[test]
fn unknown_command_exits_nonzero() {
    cli()
        .arg("frobnicate")
        .assert()
        .failure()
        .code(2)
        .stderr(predicate::str::contains("unknown command"));
}

#[test]
fn resolve_requires_a_video_id() {
    cli()
        .arg("resolve")
        .assert()
        .failure()
        .code(2)
        .stderr(predicate::str::contains("missing <VIDEO_ID>"));
}

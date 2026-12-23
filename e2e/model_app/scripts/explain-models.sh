#!/bin/sh
# Describe result types without writing the generated modules.
set -eu

gleam run -m dream_model -- --explain

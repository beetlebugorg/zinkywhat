#!/usr/bin/env bash
# Print the Homebrew formula for a released version, reading each archive's
# sha256 out of <dist-dir> (the tarballs release.yml just published). The tap
# job pipes this into Formula/zinkywhat.rb.
#
# aarch64 Linux only, and deliberately so: the driver talks to the GPIO
# character device and spidev through Linux syscalls, and the hardware is a
# Raspberry Pi. Homebrew on Linux/arm64 is the only target that makes sense.
#
# Usage: brew-formula.sh <version> <dist-dir>
set -euo pipefail

version="$1"
dist="$2"
repo="${GITHUB_REPOSITORY:-beetlebugorg/zinkywhat}"
base="https://github.com/$repo/releases/download/v$version"

sha() { shasum -a 256 "$dist/zinkywhat-$version-$1.tar.gz" | cut -d' ' -f1; }

# Resolved before the heredoc: a failing command substitution inside one is not
# caught by `set -e`, and a missing archive would yield an empty sha256.
linux_arm="$(sha aarch64-linux-gnu)"

cat <<FORMULA
class Zinkywhat < Formula
  desc "Driver for the Pimoroni Inky wHAT e-paper display"
  homepage "https://github.com/$repo"
  version "$version"
  license "MIT"

  # This drives Raspberry Pi hardware through Linux device nodes, so there is
  # no macOS build and no x86 build — neither could do anything useful.
  depends_on :linux
  depends_on arch: :arm64

  url "$base/zinkywhat-$version-aarch64-linux-gnu.tar.gz"
  sha256 "$linux_arm"

  def install
    bin.install "bin/zinky"
  end

  def caveats
    <<~EOS
      zinky needs SPI and I2C enabled, and your user in the spi, gpio and i2c
      groups:

        sudo raspi-config nonint do_spi 0
        sudo raspi-config nonint do_i2c 0
        sudo usermod -aG spi,gpio,i2c "\$USER"

      Then reboot and run: zinky probe
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/zinky version 2>&1")
  end
end
FORMULA

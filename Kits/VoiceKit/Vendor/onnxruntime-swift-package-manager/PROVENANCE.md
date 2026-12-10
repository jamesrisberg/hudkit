# ONNX Runtime Swift package

Vendored from https://github.com/microsoft/onnxruntime-swift-package-manager at
`b7fb7f7dea8a2469e6335d95a61b8f36d0dc83b2` (1.24.2, MIT; see LICENSE), unchanged, because that
repository is no longer on GitHub. The package is a thin wrapper: its binary targets download
`pod-archive-onnxruntime-c-1.24.2.zip` and `pod-archive-onnxruntime-extensions-c-0.13.0.zip`
from `download.onnxruntime.ai`, pinned by the SHA-256 checksums in Package.swift.

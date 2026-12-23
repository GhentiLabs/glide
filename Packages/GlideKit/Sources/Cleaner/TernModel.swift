import GlideCore

/// Tern E2B Compact. The trained update is merged into the 8-bit palettized Core ML weights.
enum TernModel {
    static let model = HubModel(
        repo: "Stelath/tern-e2b-compact-coreml", revision: "c81c16d6e4776ef1c0cf9c3f54e1feeca13145ee",
        files: [
            .init("tokenizer.json", 32169626, .sha256("cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f")),
            .init("tokenizer_config.json", 2740, .sha256("080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656")),
            .init("tokens.bin", 226492416, .sha256("5bc9b4288d7d1f8c09303e93c330ff7bc4bc0edf23b221e0b5dacf3e90dc7cf1")),
            .init("layers.bin", 1321205760, .sha256("0f0aa1203ce19d34a8b272168319eb3eae5bf7f19560abd37ab30210d0d8a601")),
            .init("project.mlpackage/Manifest.json", 617, .sha256("8960e9884c01c882f46495cd82432832dfacf6bc557819bc195f9c81d29caa34")),
            .init("project.mlpackage/Data/com.apple.CoreML/model.mlmodel", 3823, .sha256("e219500e28f7fa4a3ed500a1d0f52bcaf39b255ac3c7bb35b56b92cbdf5d79b0")),
            .init("project.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 14068032, .sha256("e651215b333097349d5bd6e6866d28d44fa1f6ee19497e65419d0dada725dded")),
            .init("body0.mlpackage/Manifest.json", 617, .sha256("cee8a43ce66caa9422074816bb1b2d23bd0a97a8f37aba4a064a549efd1fa41f")),
            .init("body0.mlpackage/Data/com.apple.CoreML/model.mlmodel", 153594, .sha256("b1da3283c7167502798661ef1690637ff2eb7ba116672b84d930f45fcf36e84b")),
            .init("body0.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 191313664, .sha256("ecb933796f6f236540bd55f4a15a6877c7a00433721e3facb37c1d5191727e76")),
            .init("body1.mlpackage/Manifest.json", 617, .sha256("f077c86350e323b9968979d8886fc4ffb71a2ec06f85d8b99918326fa28a7116")),
            .init("body1.mlpackage/Data/com.apple.CoreML/model.mlmodel", 155629, .sha256("ef5a329aab68c35407313fee2aa268074285aa4af139fc28e80939220d6940cc")),
            .init("body1.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 191313664, .sha256("049c3fcccdb9356ff603bda3e8aefa742bc4b79bf937f82bba91a3b82384ca52")),
            .init("body2.mlpackage/Manifest.json", 617, .sha256("68c039296fdf46ce4229483486102279cfd2a719c581ef6225482305a925cf40")),
            .init("body2.mlpackage/Data/com.apple.CoreML/model.mlmodel", 155217, .sha256("ddfe5e4ce4ca9b13d18ee3282061cdb6c679ada4f8c9da74fc243fdd1a14f946")),
            .init("body2.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 191313088, .sha256("6b2b714ca8b12f755385e8e0743adac6c4527509644adcc7b6d9cc318c9e2de9")),
            .init("body3.mlpackage/Manifest.json", 617, .sha256("0b3ae12f7656dde7bc8bb47eaf5223702aa43d5407996936dd30a639e4050c6e")),
            .init("body3.mlpackage/Data/com.apple.CoreML/model.mlmodel", 99709, .sha256("a37426e87e2aee9dc5b83f86ca56ee5adfbf3d8036c1589d7e1c18a541ec4100")),
            .init("body3.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 330025408, .sha256("b2bb2c837a24b8736aeda66f16ce2268b92dee35643a94bd9ce001bf339c20f6")),
            .init("body4.mlpackage/Manifest.json", 617, .sha256("ac93bb32ef0f42b65c57e7cd79f97ff59f3b29b49f26b4ee88560200bba7b9e5")),
            .init("body4.mlpackage/Data/com.apple.CoreML/model.mlmodel", 99709, .sha256("65053f7bcd928fb6e7c5d0295a8d30fbdefb84ccbb31fcb25e78bc80c2c91b78")),
            .init("body4.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 330025408, .sha256("9bc1b43f82ae5b163b7b03979327f5bf81c892be9efb35cf28ff1b11eb8ee189")),
            .init("body5.mlpackage/Manifest.json", 617, .sha256("c7a542397e273f7551462208e422caf590e0ac6f3f83c13a825078fdbb1de3a4")),
            .init("body5.mlpackage/Data/com.apple.CoreML/model.mlmodel", 99709, .sha256("3bac61e49fac1c3bf0e60f12622a85c2f384d00e63b7e55c7b2c4306e03cac62")),
            .init("body5.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 330025408, .sha256("6e68815d679bb95870cfdb135fe23619b750daac8720d71fdbffeac5340d56e9")),
            .init("body6.mlpackage/Manifest.json", 617, .sha256("b05f94a74abf96f4c5516d3fc3bd155387f65e38c33c57de6b8b76c6a8f21b41")),
            .init("body6.mlpackage/Data/com.apple.CoreML/model.mlmodel", 99709, .sha256("77436b020860ae6b95a46333bf558c1da0c3a45e46a6f01ef19449d731ee72c4")),
            .init("body6.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 330025408, .sha256("7a641b352a14e6a79ca7d520273876363468e91572e22f974cc1fadeddcd3c00")),
            .init("head0.mlpackage/Manifest.json", 617, .sha256("9d401a00eb9d4d70ac2303df93f6180010a07821e225911d7cee6acf55e1bb11")),
            .init("head0.mlpackage/Data/com.apple.CoreML/model.mlmodel", 15757, .sha256("8b77237d6af66149974d2e2e7fe47c037f51ea2c203400645a3d4bb78509f50f")),
            .init("head0.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 205557952, .sha256("167147f422576a952ea20e7b7acc081547bcc886db117e40b05dbf4265b9add0")),
            .init("head1.mlpackage/Manifest.json", 617, .sha256("ef7d1c01a9911e29203b8c1d229756fa55c19f40d1c84d24b1d32c9d29f4005a")),
            .init("head1.mlpackage/Data/com.apple.CoreML/model.mlmodel", 15757, .sha256("8b77237d6af66149974d2e2e7fe47c037f51ea2c203400645a3d4bb78509f50f")),
            .init("head1.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 205557952, .sha256("21980c216d1fe0a379c641085aa5da152d8900c37b6d1317d8e316fa433b4d32")),
        ])
}

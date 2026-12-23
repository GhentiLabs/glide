import GlideCore

/// Tern E2B for Core ML. The MLX adapter is already included in the decoder weights.
enum TernModel {
    static let model = HubModel(
        repo: "Stelath/tern-e2b-coreml", revision: "8acece6db26dfa31f7fab49afddcc170fced50d5",
        files: [
            .init("tokenizer.json", 32169626, .sha256("cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f")),
            .init("tokenizer_config.json", 2740, .sha256("080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656")),
            .init("tokens.bin", 226492416, .sha256("5bc9b4288d7d1f8c09303e93c330ff7bc4bc0edf23b221e0b5dacf3e90dc7cf1")),
            .init("layers.bin", 1321205760, .sha256("0f0aa1203ce19d34a8b272168319eb3eae5bf7f19560abd37ab30210d0d8a601")),
            .init("project.mlpackage/Manifest.json", 617, .sha256("8960e9884c01c882f46495cd82432832dfacf6bc557819bc195f9c81d29caa34")),
            .init("project.mlpackage/Data/com.apple.CoreML/model.mlmodel", 3712, .sha256("a4a585a3d13f9b32e858919a660956fc250fc54e9e6b1942d13433504a24ef73")),
            .init("project.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 27543808, .sha256("b5c3b4b9d0e626b4b8d7d733a56748e0c7a5b3587ae6e312decdadede5a36ccd")),
            .init("body0.mlpackage/Manifest.json", 617, .sha256("cee8a43ce66caa9422074816bb1b2d23bd0a97a8f37aba4a064a549efd1fa41f")),
            .init("body0.mlpackage/Data/com.apple.CoreML/model.mlmodel", 148652, .sha256("bd11bd81279420ca542945ad69ee18037bd2a989a1eb4539878fa6ce9041082d")),
            .init("body0.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 376032192, .sha256("4a595a5b2eb81046b3e07beaf1bec23bf89dc696caf18038276e2b170daa15a5")),
            .init("body1.mlpackage/Manifest.json", 617, .sha256("f077c86350e323b9968979d8886fc4ffb71a2ec06f85d8b99918326fa28a7116")),
            .init("body1.mlpackage/Data/com.apple.CoreML/model.mlmodel", 150687, .sha256("e8f1e90f294e270a6d3eb09dac9652def81782e68fdb9a1fb831c641e9a48f3d")),
            .init("body1.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 376032192, .sha256("c6273799f61199f1d5b1e04e876f7d607a9c97e9abbd4dd73087863be931457c")),
            .init("body2.mlpackage/Manifest.json", 617, .sha256("68c039296fdf46ce4229483486102279cfd2a719c581ef6225482305a925cf40")),
            .init("body2.mlpackage/Data/com.apple.CoreML/model.mlmodel", 150275, .sha256("bdd23112618d920b730737fb5db28b1e6467d6a1113c4cf5d7c1ba8077678072")),
            .init("body2.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 376031616, .sha256("d21b98dfc99a58f8b7863df8ad1b6f2855164f29e250d5ee72825b1663e4fe80")),
            .init("body3.mlpackage/Manifest.json", 617, .sha256("0b3ae12f7656dde7bc8bb47eaf5223702aa43d5407996936dd30a639e4050c6e")),
            .init("body3.mlpackage/Data/com.apple.CoreML/model.mlmodel", 95861, .sha256("5787d7c6307b6155f7420b82ff4e19ab2254c399e5544df5f671ef2388d6d993")),
            .init("body3.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 649715968, .sha256("a9c3abaf0c5cdf5be993a17d0508ba3c48c9ac2c63f9643232effeca4e2234a7")),
            .init("body4.mlpackage/Manifest.json", 617, .sha256("ac93bb32ef0f42b65c57e7cd79f97ff59f3b29b49f26b4ee88560200bba7b9e5")),
            .init("body4.mlpackage/Data/com.apple.CoreML/model.mlmodel", 95861, .sha256("281202dfd446b40a4e2cd2787bed75816248e48402cc54596c7d6a8bc24cd762")),
            .init("body4.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 649715968, .sha256("73ee4096469e288f8a33c62f0cf5606b2b5e8b653edfc14188b4d778c56d43b5")),
            .init("body5.mlpackage/Manifest.json", 617, .sha256("c7a542397e273f7551462208e422caf590e0ac6f3f83c13a825078fdbb1de3a4")),
            .init("body5.mlpackage/Data/com.apple.CoreML/model.mlmodel", 95861, .sha256("b32906e12655c80b24f9e3d28ef9417542372df7268a69863bf4d67ed66389f4")),
            .init("body5.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 649715968, .sha256("c9c5995f19d9cd20cc38bedc6eac522a9f560f3254dedb1ad4e4c5381b6a94b4")),
            .init("body6.mlpackage/Manifest.json", 617, .sha256("b05f94a74abf96f4c5516d3fc3bd155387f65e38c33c57de6b8b76c6a8f21b41")),
            .init("body6.mlpackage/Data/com.apple.CoreML/model.mlmodel", 95861, .sha256("8aeae1fc3f73140058cbec5d88eaa1be14092a83eeeea949d36300afc5692de8")),
            .init("body6.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 649715968, .sha256("beb905c91c0aa60e7f2cc036ceecd8806836e89aea78ad6cdc8d086c99f9be80")),
            .init("head0.mlpackage/Manifest.json", 617, .sha256("9d401a00eb9d4d70ac2303df93f6180010a07821e225911d7cee6acf55e1bb11")),
            .init("head0.mlpackage/Data/com.apple.CoreML/model.mlmodel", 14871, .sha256("1d995260bfd5afd43449472e27a3fa5ef1645112b75cb5986246adf0058ae807")),
            .init("head0.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 402689728, .sha256("ae711f42ab3add5f523367a88da6d2fcc8616facbce07996564c9bdeb1b62a9c")),
            .init("head1.mlpackage/Manifest.json", 617, .sha256("ef7d1c01a9911e29203b8c1d229756fa55c19f40d1c84d24b1d32c9d29f4005a")),
            .init("head1.mlpackage/Data/com.apple.CoreML/model.mlmodel", 14871, .sha256("e8c9c59d79ae9e918715cca11babe681c03220166a87de06ad005bc0538fad85")),
            .init("head1.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 402689728, .sha256("2dc2e32cebcc406f03b0a5d0e771f850a517fdd530b4115463a85cac0c5a8b66")),
        ])
}

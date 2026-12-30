import Foundation
import GlideCore

/// The Tern v1.0 family. Each has its own folder, so switching back doesn't download it again.
public enum TernModel: String, CaseIterable, Sendable {
    /// Tern E2B with 8-bit weights. The trained update is merged into them.
    case compact = "e2b-compact"
    case full = "e2b"
    case small = "0.8b"

    public var revision: String { hub.revision }
    public var page: URL { URL(string: "https://huggingface.co/\(hub.repo)")! }
    public var bytesToDownload: Int64 { hub.isInstalled(at: directory) ? 0 : hub.bytesToDownload(reusing: otherFolders) }

    var directory: URL { folder(for: hub.revision) }

    var previousFolders: [URL] { previousRevisions.map(folder) }

    var folders: [URL] { [directory] + previousFolders }

    private func folder(for revision: String) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("Glide/Models/tern-\(rawValue)-\(revision)", isDirectory: true)
    }

    /// Where this model's earlier versions and every version of the others are, whether or not they are installed.
    var otherFolders: [URL] {
        previousFolders + Self.allCases.filter { $0 != self }.flatMap(\.folders)
    }

    private var previousRevisions: [String] {
        switch self {
        case .compact: ["c81c16d6e4776ef1c0cf9c3f54e1feeca13145ee"]
        case .full, .small: []
        }
    }

    var hub: HubModel {
        switch self {
        case .compact: Self.compactFiles
        case .full: Self.fullFiles
        case .small: Self.smallFiles
        }
    }

    private static let compactFiles = HubModel(
        repo: "Stelath/tern-e2b-compact-coreml", revision: "e941032bca933d27d35912eb82d40c930658744b",
        files: [
            .init("tokenizer.json", 32169626, .sha256("cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f")),
            .init("tokenizer_config.json", 2740, .sha256("080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656")),
            .init("tokens.bin", 226492416, .sha256("5bc9b4288d7d1f8c09303e93c330ff7bc4bc0edf23b221e0b5dacf3e90dc7cf1")),
            .init("layers.bin", 1321205760, .sha256("0f0aa1203ce19d34a8b272168319eb3eae5bf7f19560abd37ab30210d0d8a601")),
            .init("project.mlpackage/Manifest.json", 617, .sha256("8960e9884c01c882f46495cd82432832dfacf6bc557819bc195f9c81d29caa34")),
            .init("project.mlpackage/Data/com.apple.CoreML/model.mlmodel", 3823, .sha256("c59e35e395cd7dc49e1d3c4a0f7ae026fc2fa540f0244761db82fca0705c0255")),
            .init("project.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 14068032, .sha256("e651215b333097349d5bd6e6866d28d44fa1f6ee19497e65419d0dada725dded")),
            .init("body0.mlpackage/Manifest.json", 617, .sha256("cee8a43ce66caa9422074816bb1b2d23bd0a97a8f37aba4a064a549efd1fa41f")),
            .init("body0.mlpackage/Data/com.apple.CoreML/model.mlmodel", 153594, .sha256("22e5fa799166a5e1265b83ea5b11065d19b5863c7af6b39c1938340809045a61")),
            .init("body0.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 191313664, .sha256("ecb933796f6f236540bd55f4a15a6877c7a00433721e3facb37c1d5191727e76")),
            .init("body1.mlpackage/Manifest.json", 617, .sha256("f077c86350e323b9968979d8886fc4ffb71a2ec06f85d8b99918326fa28a7116")),
            .init("body1.mlpackage/Data/com.apple.CoreML/model.mlmodel", 155629, .sha256("0f94f9a6b852025374d780baad564c681e68274260b8c0340958d069dda7e6ab")),
            .init("body1.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 191313664, .sha256("049c3fcccdb9356ff603bda3e8aefa742bc4b79bf937f82bba91a3b82384ca52")),
            .init("body2.mlpackage/Manifest.json", 617, .sha256("68c039296fdf46ce4229483486102279cfd2a719c581ef6225482305a925cf40")),
            .init("body2.mlpackage/Data/com.apple.CoreML/model.mlmodel", 155217, .sha256("b231d2e886f2e94fd209c31abb649933fac35918342d520c95dea8a8804076f4")),
            .init("body2.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 191313088, .sha256("6b2b714ca8b12f755385e8e0743adac6c4527509644adcc7b6d9cc318c9e2de9")),
            .init("body3.mlpackage/Manifest.json", 617, .sha256("0b3ae12f7656dde7bc8bb47eaf5223702aa43d5407996936dd30a639e4050c6e")),
            .init("body3.mlpackage/Data/com.apple.CoreML/model.mlmodel", 99709, .sha256("043832d47c425c381d1f060df7e4a1f309f0f9509fd5a8b4e7d188b319a3aabd")),
            .init("body3.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 330025408, .sha256("b2bb2c837a24b8736aeda66f16ce2268b92dee35643a94bd9ce001bf339c20f6")),
            .init("body4.mlpackage/Manifest.json", 617, .sha256("ac93bb32ef0f42b65c57e7cd79f97ff59f3b29b49f26b4ee88560200bba7b9e5")),
            .init("body4.mlpackage/Data/com.apple.CoreML/model.mlmodel", 99709, .sha256("8d0838acfd5936b5e5fe395691d59ba11f8aad126d5114a17e7dd7a345000be5")),
            .init("body4.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 330025408, .sha256("9bc1b43f82ae5b163b7b03979327f5bf81c892be9efb35cf28ff1b11eb8ee189")),
            .init("body5.mlpackage/Manifest.json", 617, .sha256("c7a542397e273f7551462208e422caf590e0ac6f3f83c13a825078fdbb1de3a4")),
            .init("body5.mlpackage/Data/com.apple.CoreML/model.mlmodel", 99709, .sha256("8123ce5d97dc27b85dc1e5974086968fff4e2205f6e65555769d336d5a6313db")),
            .init("body5.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 330025408, .sha256("6e68815d679bb95870cfdb135fe23619b750daac8720d71fdbffeac5340d56e9")),
            .init("body6.mlpackage/Manifest.json", 617, .sha256("b05f94a74abf96f4c5516d3fc3bd155387f65e38c33c57de6b8b76c6a8f21b41")),
            .init("body6.mlpackage/Data/com.apple.CoreML/model.mlmodel", 99709, .sha256("68a10717c4ba40d56aa74b49c4335dfdffd4429478ce36840c537cf3c887386b")),
            .init("body6.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 330025408, .sha256("7a641b352a14e6a79ca7d520273876363468e91572e22f974cc1fadeddcd3c00")),
            .init("head0.mlpackage/Manifest.json", 617, .sha256("9d401a00eb9d4d70ac2303df93f6180010a07821e225911d7cee6acf55e1bb11")),
            .init("head0.mlpackage/Data/com.apple.CoreML/model.mlmodel", 15757, .sha256("3d8ed452f0d2951dffc2282a540754000d285e92a120a9dcb431f62be676b791")),
            .init("head0.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 205557952, .sha256("167147f422576a952ea20e7b7acc081547bcc886db117e40b05dbf4265b9add0")),
            .init("head1.mlpackage/Manifest.json", 617, .sha256("ef7d1c01a9911e29203b8c1d229756fa55c19f40d1c84d24b1d32c9d29f4005a")),
            .init("head1.mlpackage/Data/com.apple.CoreML/model.mlmodel", 15757, .sha256("3d8ed452f0d2951dffc2282a540754000d285e92a120a9dcb431f62be676b791")),
            .init("head1.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 205557952, .sha256("21980c216d1fe0a379c641085aa5da152d8900c37b6d1317d8e316fa433b4d32")),
        ])

    private static let fullFiles = HubModel(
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

    private static let smallFiles = HubModel(
        repo: "Stelath/tern-0.8b-coreml", revision: "e645972211ccda3a9850e73023a5366eb180fa60",
        files: [
            .init("body0.mlpackage/Manifest.json", 617, .sha256("139a06a447e71395f574a5eb282bac91db156e53b9bd5ceaf9546d0cd81bcfa1")),
            .init("body0.mlpackage/Data/com.apple.CoreML/model.mlmodel", 562283, .sha256("ef9a28d33980b04457562a060ce19b11ee1959b46d9e43663883950bc0b6e0ba")),
            .init("body0.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 255662848, .sha256("edbe26949620a4958f079af6064315625ee7b24db7892963db3ac09cbd68bd96")),
            .init("body1.mlpackage/Manifest.json", 617, .sha256("85d3d0695d26987ffee2d22fcd8033230d356a636ae426531cefba2dbc395842")),
            .init("body1.mlpackage/Data/com.apple.CoreML/model.mlmodel", 564828, .sha256("6e8aae0f62e03498d8559ce92027c538180e541922ce9b6c8f6de788e788fcd6")),
            .init("body1.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 255664960, .sha256("fc939826a06c49fb1e717ba5c8aa28a54302163113cb0e8b9e619ce9d429012b")),
            .init("head.mlpackage/Manifest.json", 617, .sha256("68a1a4d8ea6b508e7972ce1137fe5b9618b850fc11e0eba85e184a7e7a800d51")),
            .init("head.mlpackage/Data/com.apple.CoreML/model.mlmodel", 28369, .sha256("0454009dce82cc22ce2da32cba2f80e96ef063002cfa804dbc9374b008bd58fe")),
            .init("head.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 508591552, .sha256("bdbc69c058fb93434e33ab821eea95674b5c8fa6c2faa63e8e8d984deeb1c6bb")),
            .init("train.json", 19149, .sha256("faf7b5942650cb431a1f8c69562c362ae8839cbca3be0008b03df6178daf4221")),
            .init("train.safetensors", 4367024, .sha256("19606de48b2eda018e0d54907d028c2fa0a7c75b350fcd7cc4cd0f2b42e7125a")),
            .init("embed.bin", 508559360, .sha256("5cd0b959c234b7fc0e3f811a8da198bafe1dcefab03a153d5e76000a5d58c2e8")),
            .init("chat_template.jinja", 7755, .sha256("273d8e0e683b885071fb17e08d71e5f2a5ddfb5309756181681de4f5a1822d80")),
            .init("tokenizer.json", 19989339, .sha256("a5cd9732badce41de57e6efce8302930ded1c1188c5f81feb2bd6c24c4a1941f")),
            .init("tokenizer_config.json", 1466, .sha256("f6fdf337c2c5f4ed8190168a772c83f5c9364d225abae63223fde372e3cfb71f")),
        ])
}

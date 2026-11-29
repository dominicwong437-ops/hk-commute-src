import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../config/trusted_keys.dart';

enum ManifestVerifyResult {
  ok,
  badSignature,
  unknownKey,
  malformed,
}

/// Pure-Dart Ed25519 detached signature verifier for `manifest.json`.
class ManifestVerifier {
  ManifestVerifier._();

  static final Ed25519 _ed25519 = Ed25519();

  /// Verifies [manifestBytes] against [sigPayload] (`manifest.json.sig` JSON
  /// containing `keyId` and base64 `signature`) using [keys].
  static Future<ManifestVerifyResult> verify(
    List<int> manifestBytes,
    String sigPayload,
    List<TrustedPublicKey> keys,
  ) async {
    try {
      final decoded = jsonDecode(sigPayload);
      if (decoded is! Map<String, dynamic>) {
        return ManifestVerifyResult.malformed;
      }
      final keyId = decoded['keyId']?.toString() ?? '';
      final sigB64 = decoded['signature']?.toString() ?? '';
      if (keyId.isEmpty || sigB64.isEmpty) {
        return ManifestVerifyResult.malformed;
      }

      final matching = keys.where((k) => k.keyId == keyId && !k.isPlaceholder);
      if (matching.isEmpty) {
        return ManifestVerifyResult.unknownKey;
      }

      final sigBytes = base64Decode(sigB64);
      if (sigBytes.length != 64) {
        return ManifestVerifyResult.malformed;
      }

      for (final key in matching) {
        final pubBytes = base64Decode(key.publicKeyBase64);
        if (pubBytes.length != 32) {
          return ManifestVerifyResult.malformed;
        }
        final publicKey = SimplePublicKey(pubBytes, type: KeyPairType.ed25519);
        final isValid = await _ed25519.verify(
          manifestBytes,
          signature: Signature(sigBytes, publicKey: publicKey),
        );
        if (isValid) {
          return ManifestVerifyResult.ok;
        }
      }
      return ManifestVerifyResult.badSignature;
    } catch (_) {
      return ManifestVerifyResult.malformed;
    }
  }
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';

/// The signed archive digest covers the factory images used for USB flashing.
class FirmwareManifest {
  const FirmwareManifest._(this.size, this.hash);

  final int size;
  final String hash;

  // Uncompressed P-256 point from the firmware's include/ss2k-release-public.pem.
  static const _publisherPoint =
      'BE3Qo5k1NLKqL/R3xnZon3MpkX9sfYYdrjx3x80uyFRICfAv4WRq3sXrG/gGyDSJiO/QRlVL06kb7Z50qBLSeCQ=';

  static FirmwareManifest verify(
    Uint8List raw,
    Uint8List signature, {
    required String tag,
    required String archiveName,
  }) {
    if (!_validSignature(raw, signature)) {
      throw const FormatException('Invalid firmware manifest signature.');
    }
    final manifest = jsonDecode(utf8.decode(raw));
    if (manifest is! Map || manifest['schema'] != 1 || manifest['tag'] != tag) {
      throw FormatException('Firmware manifest does not match release $tag.');
    }
    final archive = manifest['archive'];
    if (archive is! Map ||
        archive['name'] != archiveName ||
        archive['size'] is! int ||
        archive['size'] <= 0 ||
        archive['sha256'] is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(archive['sha256'])) {
      throw const FormatException('Invalid archive in firmware manifest.');
    }
    return FirmwareManifest._(archive['size'], archive['sha256']);
  }

  void checkArchive(Uint8List bytes) {
    if (bytes.length != size || sha256.convert(bytes).toString() != hash) {
      throw const FormatException(
        'Firmware ZIP differs from the signed manifest.',
      );
    }
  }

  static bool _validSignature(Uint8List raw, Uint8List signature) {
    if (signature.length < 8 || signature.length > 72) return false;
    try {
      final parser = ASN1Parser(signature);
      final parts = (parser.nextObject() as ASN1Sequence).elements!;
      if (parser.hasNext() || parts.length != 2) return false;
      final r = (parts[0] as ASN1Integer).integer!;
      final s = (parts[1] as ASN1Integer).integer!;
      final curve = ECDomainParameters('prime256v1');
      if (r <= BigInt.zero ||
          s <= BigInt.zero ||
          r >= curve.n ||
          s >= curve.n) {
        return false;
      }
      final point = curve.curve.decodePoint(base64Decode(_publisherPoint));
      final signer = ECDSASigner(SHA256Digest())
        ..init(
          false,
          PublicKeyParameter<ECPublicKey>(ECPublicKey(point, curve)),
        );
      return signer.verifySignature(raw, ECSignature(r, s));
    } catch (_) {
      return false;
    }
  }
}

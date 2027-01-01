// Sends one song file straight from phone to phone, using Google Nearby
// Connections. The real work is in NearbyTransferPlugin (Kotlin and Swift).
// TrackTransferService decides who sends what. This file only does the steps:
// connect, compare codes, open the channel, move the file, clean up.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

/// One consented Nearby Connections FILE payload at a time per device.
class LocalFileTransfer {
  const LocalFileTransfer();

  static const _channel = MethodChannel('ridesync/nearby_file_transfer');

  Future<void> sendFile({
    required String offerId,
    required File file,
    required int size,
    required Future<String> Function(String) verifyPeer,
    required Future<void> Function() waitForPeerChannel,
  }) => _transfer(offerId, file, size, true, verifyPeer, waitForPeerChannel);

  Future<void> receiveFile({
    required String offerId,
    required File stagingFile,
    required int size,
    required Future<String> Function(String) verifyPeer,
    required Future<void> Function() waitForPeerChannel,
  }) => _transfer(
    offerId,
    stagingFile,
    size,
    false,
    verifyPeer,
    waitForPeerChannel,
  );

  Future<void> _transfer(
    String id,
    File file,
    int size,
    bool sending,
    Future<String> Function(String) verifyPeer,
    Future<void> Function() waitForPeerChannel,
  ) async {
    String tag(String role) => sha256
        .convert(utf8.encode('RideSync file $role $id'))
        .toString()
        .substring(0, 32);
    try {
      final localCode = await _channel
          .invokeMethod<String>('connect', {
            'id': id,
            'path': file.path,
            'size': size,
            'sending': sending,
            'advertiserTag': tag('advertiser'),
            'requestTag': tag('recipient'),
          })
          .timeout(const Duration(seconds: 45));
      if (localCode == null || localCode.isEmpty) {
        throw StateError('Nearby file channel could not authenticate');
      }
      final peerCode = await verifyPeer(localCode)
          .timeout(const Duration(seconds: 12));
      // Both phones see the same code only if they are really connected to each other.
      // The codes are compared over the Bluetooth link, which is already trusted.
      if (peerCode != localCode) {
        throw StateError('Nearby file channel belongs to a different peer');
      }
      await _channel
          .invokeMethod<void>('verify', {'id': id, 'code': peerCode})
          .timeout(const Duration(seconds: 25));
      await waitForPeerChannel().timeout(const Duration(seconds: 12));
      await _channel
          .invokeMethod<void>('transfer', {'id': id})
          .timeout(const Duration(minutes: 3));
    } finally {
      await cancel(id);
    }
  }

  Future<void> cancel(String offerId) =>
      _channel.invokeMethod<void>('cancel', {'id': offerId});
}

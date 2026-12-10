// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/security/push_account_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('explicit account must already exist locally', () {
    expect(PushAccountPolicy.resolve('b', ['a', 'b']), 'b');
    expect(PushAccountPolicy.resolve('unknown', ['a', 'b']), isNull);
    expect(PushAccountPolicy.resolve('', ['a']), isNull);
  });

  test('missing account must never select an arbitrary account', () {
    expect(PushAccountPolicy.resolve(null, ['a']), 'a');
    expect(PushAccountPolicy.resolve(null, ['a', 'a']), 'a');
    expect(PushAccountPolicy.resolve(null, ['a', 'b']), isNull);
    expect(PushAccountPolicy.resolve(null, []), isNull);
  });
}

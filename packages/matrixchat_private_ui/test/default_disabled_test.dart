// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter_test/flutter_test.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';

void main() {
  test('ordinary builds never enable the experimental lab', () {
    expect(privateLabEnabled, isFalse);
  });
}

// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'flows/auth_flows.dart';
import 'flows/basic_messaging.dart';
import 'flows/chat_flows.dart';
import 'flows/login_and_chat_backup.dart';
import 'flows/multi_account.dart';
import 'utils/fluffy_chat_tester.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // These flows deliberately share accounts, recovery keys and room state.
  // Keep them in one widget-test zone and start the application only once.
  // Restarting main() between flows leaves old SDK sync tasks alive and can
  // attribute asynchronous logout errors to a previously completed test.
  testWidgets('MatrixChat complete session journey', (tester) async {
    await tester.startFluffyChatTest();
    await loginAndChatBackup(tester);
    await basicMessaging(tester);
    await multiAccount(tester);
    await archiveChats(tester);
    await finalLogout(tester);
  });
}

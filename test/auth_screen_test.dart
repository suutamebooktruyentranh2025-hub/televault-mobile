import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/main.dart';
import 'package:televault/screens/auth_screen.dart';
import 'package:televault/services/telegram/auth_service.dart';

import 'test_helpers.dart';

void main() {
  testWidgets('shows phone form on waitPhone and submits', (tester) async {
    String? submittedPhone;
    await pumpWithSettings(
      tester,
      AuthScreen(
        state: AuthState.waitPhone,
        onPhone: (p) async => submittedPhone = p,
        onCode: (_) async {},
        onPassword: (_) async {},
      ),
    );
    expect(find.textContaining('Số điện thoại'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '+84900000001');
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(submittedPhone, '+84900000001');
  });

  testWidgets('shows code form on waitCode', (tester) async {
    await pumpWithSettings(
      tester,
      AuthScreen(
        state: AuthState.waitCode,
        onPhone: (_) async {},
        onCode: (_) async {},
        onPassword: (_) async {},
      ),
    );
    expect(find.textContaining('Mã xác nhận'), findsOneWidget);
  });

  testWidgets('shows password form on waitPassword', (tester) async {
    await pumpWithSettings(
      tester,
      AuthScreen(
        state: AuthState.waitPassword,
        onPhone: (_) async {},
        onCode: (_) async {},
        onPassword: (_) async {},
      ),
    );
    expect(find.textContaining('Mật khẩu'), findsOneWidget);
  });

  testWidgets('renders notice banner when noticeText is provided and hides when null', (tester) async {
    await pumpWithSettings(
      tester,
      AuthScreen(
        state: AuthState.waitPhone,
        noticeText: 'Phiên cục bộ đã được làm mới.',
        onPhone: (_) async {},
        onCode: (_) async {},
        onPassword: (_) async {},
      ),
    );
    expect(find.text('Phiên cục bộ đã được làm mới.'), findsOneWidget);
    expect(find.byIcon(Icons.info_outline_rounded), findsOneWidget);

    await pumpWithSettings(
      tester,
      AuthScreen(
        state: AuthState.waitPhone,
        onPhone: (_) async {},
        onCode: (_) async {},
        onPassword: (_) async {},
      ),
    );
    expect(find.text('Phiên cục bộ đã được làm mới.'), findsNothing);
    expect(find.byIcon(Icons.info_outline_rounded), findsNothing);
  });

  testWidgets('BootErrorCardScaffold prioritizes Reset & Retry on encryption key errors', (tester) async {
    var retried = 0;
    var reset = 0;
    await pumpWithSettings(
      tester,
      BootErrorCardScaffold(
        title: 'Không thể khởi động TeleVault',
        error: 'TdException(401, Wrong database encryption key)',
        hint: 'Dữ liệu Telegram trên đám mây vẫn an toàn.',
        isEncryptionKeyError: true,
        retryLabel: 'Thử lại',
        resetLabel: 'Đặt lại phiên cục bộ & thử lại',
        onRetry: () async => retried++,
        onResetSession: () async => reset++,
      ),
    );

    final filled = find.byType(FilledButton);
    final outlined = find.byType(OutlinedButton);
    expect(filled, findsOneWidget);
    expect(outlined, findsOneWidget);
    expect(
      find.descendant(of: filled, matching: find.text('Đặt lại phiên cục bộ & thử lại')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: outlined, matching: find.text('Thử lại')),
      findsOneWidget,
    );

    await tester.tap(filled);
    await tester.pump();
    await tester.tap(outlined);
    await tester.pump();
    expect(reset, 1);
    expect(retried, 1);
  });

  testWidgets('BootErrorCardScaffold prioritizes Retry on generic boot errors', (tester) async {
    var retried = 0;
    var reset = 0;
    await pumpWithSettings(
      tester,
      BootErrorCardScaffold(
        title: 'Không thể khởi động TeleVault',
        error: 'TimeoutException',
        hint: 'Vui lòng thử lại.',
        isEncryptionKeyError: false,
        retryLabel: 'Thử lại',
        resetLabel: 'Đặt lại phiên cục bộ',
        onRetry: () async => retried++,
        onResetSession: () async => reset++,
      ),
    );

    final filled = find.byType(FilledButton);
    final outlined = find.byType(OutlinedButton);
    expect(
      find.descendant(of: filled, matching: find.text('Thử lại')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: outlined, matching: find.text('Đặt lại phiên cục bộ')),
      findsOneWidget,
    );

    await tester.tap(filled);
    await tester.pump();
    await tester.tap(outlined);
    await tester.pump();
    expect(retried, 1);
    expect(reset, 1);
  });

  testWidgets('AuthScreen ignores duplicate onSubmitted while busy', (tester) async {
    var calls = 0;
    await pumpWithSettings(
      tester,
      AuthScreen(
        state: AuthState.waitPhone,
        onPhone: (_) async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        },
        onCode: (_) async {},
        onPassword: (_) async {},
      ),
    );

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 80));
    expect(calls, 1);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vitalcare_mobile/vitalcare/view/chat_screen.dart';

void main() {
  // A phone: tall enough for the roomy composer, short enough that the keyboard makes it compact.
  testWidgets(
    'the message box stays the same box, focused, when the keyboard comes up',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(
          home: ChatScreen(clinicId: 'c1', clinicName: 'VitalCare Clinic'),
        ),
      );
      expect(find.text('Đính kèm ảnh'), findsOneWidget); // roomy layout

      await tester.tap(find.byType(TextField));
      await tester.pump();
      final before = tester.state<EditableTextState>(find.byType(EditableText));
      expect(before.widget.focusNode.hasFocus, isTrue);

      // The keyboard rises: the composer goes compact around the field.
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pump();
      expect(find.text('Đính kèm ảnh'), findsNothing); // compact layout

      final after = tester.state<EditableTextState>(find.byType(EditableText));
      expect(identical(before, after), isTrue, reason: 'the field was rebuilt');
      expect(after.widget.focusNode.hasFocus, isTrue, reason: 'focus was lost');

      await tester.enterText(find.byType(TextField), 'Xin chào bác sĩ');
      await tester.pump();
      expect(find.text('Xin chào bác sĩ'), findsOneWidget);
    },
  );
}

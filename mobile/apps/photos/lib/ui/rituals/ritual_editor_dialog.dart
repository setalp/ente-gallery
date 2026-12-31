import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/models/base/id.dart";
import "package:photos/models/rituals/ritual_models.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/notification_service.dart";
import "package:photos/theme/colors.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/device_folders/folder_actions.dart";

Future<void> showRitualEditor(BuildContext context, {Ritual? ritual}) {
  final strings = context.strings;
  final days = ritual?.daysOfWeek.toList() ?? List.filled(7, true);
  var folder = ritual?.folder;
  var title = ritual?.title ?? "";
  var time = ritual?.timeOfDay ?? const TimeOfDay(hour: 9, minute: 0);
  var reminders = ritual?.remindersEnabled ?? false;
  return showBottomSheetComponent<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => BottomSheetComponent(
        title: ritual == null
            ? strings.ritualCreateNewTitle
            : strings.ritualEdit,
        isScrollable: true,
        shrinkWrap: true,
        isKeyboardAware: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: Spacing.lg,
          children: [
            TextInputComponent(
              initialValue: ritual?.title,
              textCapitalization: TextCapitalization.sentences,
              hintText: strings.ritualEnterPrompt,
              maxLength: 100,
              onChanged: (value) => setState(() => title = value.trim()),
            ),
            MenuComponent(
              title: folder?.name ?? strings.selectFolder,
              subtitle: folder?.location,
              onTap: () async {
                final selected = await selectDeviceFolder(
                  context,
                  suggestedName: title,
                );
                if (selected != null && context.mounted) {
                  setState(() => folder = selected);
                }
              },
            ),
            Text(
              strings.galleryRitualDescription,
              style: TextStyles.body.copyWith(
                color: context.componentColors.textLight,
              ),
            ),
            Text(strings.ritualChooseDaysLabel, style: TextStyles.bodyBold),
            LayoutBuilder(
              builder: (context, constraints) => Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (int i = 0; i < 7; i++)
                    _DayCircle(
                      label: MaterialLocalizations.of(
                        context,
                      ).narrowWeekdays[i],
                      selected: days[i],
                      size: (constraints.maxWidth / 8).clamp(0, 44).toDouble(),
                      colorScheme: getEnteColorScheme(context),
                      onTap: () => setState(() => days[i] = !days[i]),
                    ),
                ],
              ),
            ),
            MenuGroupComponent(
              items: [
                MenuComponent(
                  title: strings.ritualSendReminderLabel,
                  trailing: ToggleSwitchComponent(
                    selected: reminders,
                    onChanged: (enabled) async {
                      if (enabled &&
                          !await NotificationService.instance
                              .requestPermissions(context)) {
                        return;
                      }
                      if (context.mounted) setState(() => reminders = enabled);
                    },
                  ),
                ),
                if (reminders)
                  MenuComponent(
                    title: time.format(context),
                    onTap: () async {
                      final value = await showTimePicker(
                        context: context,
                        initialTime: time,
                      );
                      if (value != null && context.mounted) {
                        setState(() => time = value);
                      }
                    },
                  ),
              ],
            ),
          ],
        ),
        actions: [
          ButtonComponent(
            label: ritual == null
                ? strings.ritualCreateAction
                : strings.ritualUpdate,
            isDisabled: title.isEmpty || folder == null || !days.contains(true),
            shouldShowSuccessState: false,
            onTap: () async {
              try {
                await ritualsService.saveRitual(
                  Ritual(
                    id: ritual?.id ?? newID("ritual"),
                    title: title,
                    folder: folder!,
                    daysOfWeek: days.toList(),
                    timeOfDay: time,
                    remindersEnabled: reminders,
                  ),
                );
                if (context.mounted) Navigator.pop(context);
              } catch (_) {
                if (context.mounted) {
                  showToastComponent(context, strings.somethingWentWrong);
                }
              }
            },
          ),
        ],
      ),
    ),
  );
}

class _DayCircle extends StatelessWidget {
  const _DayCircle({
    required this.label,
    required this.selected,
    required this.size,
    required this.colorScheme,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final double size;
  final EnteColorScheme colorScheme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: selected ? colorScheme.primary500 : colorScheme.fillFaint,
          borderRadius: BorderRadius.circular(size / 2),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              color: selected ? Colors.white : colorScheme.textMuted,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}

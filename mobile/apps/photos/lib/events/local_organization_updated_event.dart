import 'package:photos/events/event.dart';

/// Organization changes don't require rescanning media or running ML again.
class LocalOrganizationUpdatedEvent extends Event {}

import "package:collection/collection.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/material.dart";
import "package:photos/core/constants.dart";
import "package:photos/models/local_entity_data.dart";
import "package:photos/models/location/location.dart";
import "package:photos/models/location_tag/location_tag.dart";
import "package:photos/models/typedefs.dart";

class LocationTagStateProvider extends StatefulWidget {
  final LocalEntity<LocationTag>? locationTagEntity;
  final Location centerPoint;
  final double radius;
  final Widget child;
  const LocationTagStateProvider(
    this.child, {
    required this.centerPoint,
    this.locationTagEntity,
    required this.radius,
    super.key,
  });

  @override
  State<LocationTagStateProvider> createState() =>
      _LocationTagStateProviderState();
}

class _LocationTagStateProviderState extends State<LocationTagStateProvider> {
  late double _selectedRadius = widget.radius;
  late Location _centerPoint = widget.centerPoint;
  late List<double> _radiusValues = {
    ...defaultRadiusValues,
    widget.radius,
  }.toList()..sort();

  final Debouncer _selectedRadiusDebouncer = Debouncer(
    const Duration(milliseconds: 300),
  );
  @override
  void dispose() {
    _selectedRadiusDebouncer.cancelDebounce();
    super.dispose();
  }

  void _updateSelectedRadius(double radius) {
    _selectedRadiusDebouncer.cancelDebounceTimer();
    _selectedRadiusDebouncer.run(() async {
      if (mounted) {
        setState(() {
          _selectedRadius = radius;
        });
      }
    });
  }

  void _updateCenterPoint(Location centerPoint) {
    if (mounted) {
      setState(() {
        _centerPoint = centerPoint;
      });
    }
  }

  void _updateRadiusValues(List<double> radiusValues) {
    setState(() {
      _radiusValues = {..._radiusValues, ...radiusValues}.toList()..sort();
    });
  }

  @override
  Widget build(BuildContext context) {
    return InheritedLocationTagData(
      _selectedRadius,
      _centerPoint,
      _updateSelectedRadius,
      widget.locationTagEntity,
      _updateCenterPoint,
      _updateRadiusValues,
      _radiusValues,
      child: widget.child,
    );
  }
}

class InheritedLocationTagData extends InheritedWidget {
  final double selectedRadius;
  final Location centerPoint;
  final LocalEntity<LocationTag>? locationTagEntity;
  final VoidCallbackParamDouble updateSelectedRadius;
  final VoidCallbackParamLocation updateCenterPoint;
  final VoidCallbackParamListDouble updateRadiusValues;
  final List<double> radiusValues;
  const InheritedLocationTagData(
    this.selectedRadius,
    this.centerPoint,
    this.updateSelectedRadius,
    this.locationTagEntity,
    this.updateCenterPoint,
    this.updateRadiusValues,
    this.radiusValues, {
    required super.child,
    super.key,
  });

  static InheritedLocationTagData of(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<InheritedLocationTagData>()!;
  }

  @override
  bool updateShouldNotify(InheritedLocationTagData oldWidget) {
    return oldWidget.selectedRadius != selectedRadius ||
        !oldWidget.radiusValues.equals(radiusValues) ||
        oldWidget.centerPoint != centerPoint ||
        oldWidget.locationTagEntity != locationTagEntity;
  }
}

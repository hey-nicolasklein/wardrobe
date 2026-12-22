import 'package:form_mobile/services/form_api.dart';

/// In the stateless backend architecture, no wardrobe data lives on the server,
/// so resetting the wardrobe is purely a local operation (handled by
/// AccountCacheRepository).
class PersonalRepository {
  const PersonalRepository(this.api);

  // Kept for constructor compatibility.
  final FormApi? api;

  Future<void> resetWardrobe() async {}
}

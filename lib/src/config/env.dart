import 'package:envied/envied.dart';

part 'env.g.dart';

@Envied(path: '.env', obfuscate: true)
abstract class Env {
  @EnviedField(varName: 'BACKEND_URL')
  static final String backendUrl = _Env.backendUrl;

  // F-11: STADIA_API_KEY was removed from the client. Routing is proxied by
  // the backend, so no provider key belongs in the app bundle.
}
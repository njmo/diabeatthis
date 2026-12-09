import 'package:diabeatthis/core/firebase/local_family_firebase.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('local Firebase is opt-in and uses the isolated demo project', () {
    expect(localFamilyFirebaseRequested, isFalse);
    expect(localFamilyFirebaseEnabled, isFalse);
    expect(localFamilyFirebaseProject, 'demo-diabeatthis-family');
    expect(localFamilyFirebaseHost, '10.0.2.2');
    expect(localFamilyAuthPort, 9099);
    expect(localFamilyFirestorePort, 8087);
  });
}

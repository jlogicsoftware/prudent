import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:prudent_ui/prudent_repository.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_transport/zen_transport.dart';

import '../server_prudent_repository.dart';

/// Makes the repository that sends the requests of [person], or of nobody.
typedef PersonRepository = PrudentRepository Function(IdentityId? person);

/// What `PersonScope` makes each person's repository with. `main.dart` answers it with
/// [serverRepositoryPerPerson]. Null, as in a test with a repository of its own, leaves everyone the one
/// that `prudentRepositoryProvider` gives.
final personRepositoryProvider = Provider<PersonRepository?>((_) => null);

/// A client of their own for each person, which sends a refused request again only as that person.
///
/// The session cookie belongs to the device, not to a request. A write refused with 401 because one
/// person's hour had run out renews whatever session the device holds by then, and if someone else has
/// signed in meanwhile, sending it again would put it in their ledger (jZenDev/jZen#382). So the
/// client asks whose session was renewed, and leaves the request refused unless it is still [person]'s.
///
/// [newClient] builds the client around the renewal it is given; only the composition root knows the
/// address and the session it sends with.
Override serverRepositoryPerPerson({
  required Future<ZenResult<IdentityContract>> Function() renewSession,
  required ZenClient Function(Future<bool> Function() recoverSession) newClient,
}) => personRepositoryProvider.overrideWithValue(
  (person) => ServerPrudentRepository(
    client: newClient(
      () async => (await renewSession()).fold(
        (renewed) => person != null && renewed.toDomain().id == person,
        (_) => false,
      ),
    ),
  ),
);

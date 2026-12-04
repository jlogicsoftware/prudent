/// How a repeating plan ends, as the form offers it. The wire has one `end` field holding at most
/// one of an until-date and an occurrence count, so the form picks one of these three rather than
/// showing both and refusing a plan that sets both.
enum PlanEndKind { never, onDate, afterCount }

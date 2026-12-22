#ifndef M2_WIRE_H
#define M2_WIRE_H
#include "session.pb.h"
#define M2(name) sclereid_probe_v2_##name
#define TAG(name) M2(Session_##name##_tag)
#define LANE(name) M2(Lane_##name)
typedef M2(Session) Record;
int m2_session_start(unsigned generation, M2(Lane) lane);
int m2_write(Record record);
/* Consume one byte: -1 malformed, 0 incomplete/stale, 1 record. */
int m2_feed(unsigned char byte, Record *record);
int m2_partial(void);
void m2_fault(M2(Fault) reason);
#define EMIT(name, Type, ...) m2_write((Record){.which_payload=TAG(name), .payload.name=(M2(Type)){__VA_ARGS__}})
#endif

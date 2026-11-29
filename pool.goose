// Batch replacement for Goose pools: `import goost.pool;`.
//
// The analogue of `boost/pool/pool.hpp` is the standard library's own
// `slot_pool`, and this module does not replace it: the scalar surface stays
// `slot_pool`'s. What is added is the one operation a free/alloc pair per element
// cannot express — replacing the payload of a set of live slots in a single
// pass, with no free and no allocation at all.
//
// The implementation lives in libs/pool/batch.goose; the measurements, the
// contract and what is *not* claimed are in docs/explanation/pool-batch.md.
namespace pool;
import .libs.pool.batch;

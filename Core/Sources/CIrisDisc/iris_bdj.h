#pragma once
#include "iris_disc.h"
#include <stdatomic.h>

// libbluray opens its Java adapter synchronously on the navigation thread.
// Its worker retains this disc's context only until bd_close joins it.
typedef struct {
    iris_io io;
    char *assets;
    atomic_bool failed;
} iris_bdj;
void iris_bdj_bind(iris_bdj *context);

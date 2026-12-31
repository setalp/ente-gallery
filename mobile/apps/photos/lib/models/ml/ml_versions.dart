const faceMlVersion = 1;
const clipMlVersion = 1;

// Keep the existing ML runtime flag values.
const int mlIndexFlagRuntimeRust = 1 << 0;
const int mlIndexFlagCoreML = 1 << 1;
const int mlIndexFlagWebGPU = 1 << 2;

const fileDownloadMlLimit = 10;
const maxFileDownloadSize = 100000000;

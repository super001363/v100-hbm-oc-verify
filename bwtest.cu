// SPDX-License-Identifier: MIT
// D2D copy bandwidth probe (same methodology at each clock)
#include <cstdio>
#include <cstdlib>
#include <cuda_runtime.h>
#define CHK(x) do { cudaError_t e_=(x); if(e_){printf("CUDA err %d: %s\n", __LINE__, cudaGetErrorString(e_)); exit(1);} } while(0)
__global__ void copy4(const uint4* __restrict__ src, uint4* __restrict__ dst, size_t n) {
    size_t i = (size_t)blockIdx.x * blockDim.x + threadIdx.x;
    size_t stride = (size_t)gridDim.x * blockDim.x;
    for (; i < n; i += stride) dst[i] = src[i];
}
int main(int argc, char** argv) {
    size_t MB = 2048; size_t bytes = MB << 20; size_t n = bytes / 16;
    uint4 *a, *b;
    CHK(cudaMalloc(&a, bytes)); CHK(cudaMalloc(&b, bytes));
    CHK(cudaMemset(a, 0xA5, bytes));
    int blocks = 65535, threads = 256;
    copy4<<<blocks, threads>>>(a, b, n); CHK(cudaDeviceSynchronize());
    cudaEvent_t t0, t1; cudaEventCreate(&t0); cudaEventCreate(&t1);
    const int ITERS = 10;
    cudaEventRecord(t0);
    for (int i = 0; i < ITERS; i++) copy4<<<blocks, threads>>>(a, b, n);
    cudaEventRecord(t1); CHK(cudaEventSynchronize(t1));
    float ms; cudaEventElapsedTime(&ms, t0, t1);
    double gbs = 2.0 * bytes * ITERS / (ms / 1000.0) / 1e9;
    printf("D2D copy 2GiB x%d: %.1f ms total, %.1f GB/s\n", ITERS, ms, gbs);
    cudaError_t e = cudaGetLastError();
    if (e) { printf("kernel err: %s\n", cudaGetErrorString(e)); return 1; }
    return 0;
}

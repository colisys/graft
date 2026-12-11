# Matched VirGL window delivery

Run `sh replay.sh` from a logged-in Intel HD 4000 desktop, with the same Alpine 3.22.2 standard x86_64 ISO, LTS kernel/initramfs, v3.22 main signed APK cache and completed `scene-window.log` as [vm-gl](../RESULTS.md). The cache must include `linux-headers`. Use the scratch `vm-launch/qemu` wrapper from `../build-launcher.sh`: it executes the hypervisor-entitled local launcher against UTM's installed x86_64 softmmu framework, with UTM's firmware search path. Do not point it at a personal VM. No guest disk or writable host volume is attached. Run without other timed tests. Keep assertions enabled in both C builds and Python.

The arms run sequentially, TCP first, in one q35/HVF boot with both devices attached. Both include the same `gl.c`, `frame-client.c` measurement loop and `window.m:visible()` endpoint. Each size gets eight warmups then five batches of thirty. Both guests read back one complete RGBA buffer and wait for the validated window's one-byte TCP ACK before drawing again. For DAX **only the pixel payload changes**: guest memcpy into a single ext4 DAX slot, store a monotonically increasing tag, fence, send a one-byte TCP sequence notice. Host checks notice and mapped tag and copies into its mutable staging buffer; stamping never writes guest memory. TCP remains the control channel deliberately, not M2's virtio-serial. No pipelining, persistence flush, raw-block path, alternate GPU, or alternate capture endpoint.

Following M1/M2, QEMU shares a newly created 32 MiB regular file, not guest RAM. The guest requires a unique `/dev/pmem0` of exactly that size, verifies the entire device reads back as zero, formats ext4 with 4096-byte blocks, and requires `dax=always`. `dax-client.c` checks the DAX attribute and its mask on the actual exclusively created inode. A complete calibration pattern must occur at exactly one page-aligned offset in the host read-only mapping; there is no hardcoded filesystem offset. Calibration happens before the first DAX warmup ACK. After the last capture the guest unmounts and powers off; the harness reaps processes and removes the temporary backing and socket.

`verify.py` checks the shared scene's image statistics at both endpoints (guest last and host first frame per size), all measured sequence ranges, guest renderer, DAX evidence and shutdown. The original window code validates every sequence marker and the center pixel. This is not a cryptographic comparison of every pixel on every frame or proof of physical scanout. Reported latency is guest render start through capture ACK, not isolated memory bandwidth.

The first boot stopped **before mkfs**: BusyBox `blkid /dev/pmem0` printed nothing but the negated command did not pass. `evidence/guard-stop.txt` preserves that attempt. Rather than force formatting, the replay checks all 32 MiB against zeros in guest tmpfs before running mkfs.

## Result: same guest, Intel HD 4000, macOS 13.7.8

Median of the five guest render-to-validated-ACK batch means, ms/frame:

| RGBA size | TCP payload | DAX payload | DAX throughput / TCP |
|---|---:|---:|---:|
| 256 × 256 | 163.81 | 84.37 | 1.94× |
| 512 × 512 | 455.65 | 124.92 | 3.65× |

Both arms delivered 316 frames / 207,093,760 RGBA bytes (197.5 MiB) apiece, including warmups. Both reported VirGL/ANGLE Intel HD Graphics 4000 in their actual rendering context. This single fixed-order boot shows lower end-to-end latency for the mapped payload, not a general estimate of transport cost independent of rendering, capture, heat or host load. No other benchmark or Swift tests were launched during the timed arms.

Raw, nonignored copies: [guest serial and launch command](evidence/guest.txt), [TCP window](evidence/tcp-window.txt), [DAX window](evidence/dax-window.txt), [guest package/source requests](evidence/http.txt), [launcher and inputs](evidence/inventory.txt), [Swift tests](evidence/swift-test.txt). `python3 verify.py evidence` rechecks the recorded run without booting a VM. The [scratch path](evidence/raw-directory.txt) identifies the originals. The scratch raw logs and reproducible sources are separate from the disposable pmem file; that file did not survive shutdown.

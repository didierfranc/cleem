// Bluetooth link to the controller: search, connection, periodic reads and validated writes.
// Runs in its own FreeRTOS task; communicates through `shared` and the `commands` queue.
#pragma once

void startBleLink();
/// Forgets the saved controller (factory reset).
void forgetController();

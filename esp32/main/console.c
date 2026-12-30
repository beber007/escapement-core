/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The console over Bluetooth LE, on the ULX3S's ESP32: bytes passed both ways between
** UART0, wired to the FPGA, and the Nordic UART service, under the name and the UUIDs of
** the Pico W's console, which escapement-forth's web page looks for.
**
** fpga/soc_link.v is the other end. LINKED_GPIO high tells it that a page is connected
** and listens; the console then takes its input here, unless the USB port's DTR is raised:
** the USB comes first. It then holds UART0's RX low, and a page that listens is
** disconnected.
**
** There is no pairing, as on the Pico W: anyone near can connect.
**
** GPIO 5, 18, 19, 21, 23 and 34 are left alone: the board shares them with the FPGA's JTAG.
*/
#include <string.h>
#include "driver/gpio.h"
#include "driver/uart.h"
#include "esp_rom_sys.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "host/ble_gap.h"
#include "host/ble_gatt.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "nvs_flash.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

#ifndef LINKED_GPIO
#define LINKED_GPIO   27           /* on a ULX3S v3.1.x; 17 on a v3.0.x */
#endif
#define UART          UART_NUM_0
#define UART_TX_GPIO  1
#define UART_RX_GPIO  3
#define BAUD          115200
#define FROM_FPGA     32768        /* bytes, 2.8 s of the line: it has no flow control */
#define TO_FPGA       2048
#define CHUNK         244          /* the most in one notification */
#define LAST_MS       200          /* for TO_FPGA bytes to go out */
#define WAIT_MS       5            /* for a notification to fill */
#define HELD_US       500          /* a byte holds the line low for 78 us at most */
#define UNSEEN_MS     500          /* neither connected nor advertised, before another try */
#define NAME          "Escapement Forth"
#define NOBODY        BLE_HS_CONN_HANDLE_NONE

static const ble_uuid128_t Service =
  BLE_UUID128_INIT(0x9e,0xca,0xdc,0x24,0x0e,0xe5,0xa9,0xe0,
                   0x93,0xf3,0xa3,0xb5,0x01,0x00,0x40,0x6e);
static const ble_uuid128_t Rx =
  BLE_UUID128_INIT(0x9e,0xca,0xdc,0x24,0x0e,0xe5,0xa9,0xe0,
                   0x93,0xf3,0xa3,0xb5,0x02,0x00,0x40,0x6e);
static const ble_uuid128_t Tx =
  BLE_UUID128_INIT(0x9e,0xca,0xdc,0x24,0x0e,0xe5,0xa9,0xe0,
                   0x93,0xf3,0xa3,0xb5,0x03,0x00,0x40,0x6e);

static uint16_t TxHandle;
static uint8_t Address;
static volatile uint16_t Listening = NOBODY;   /* the connection that asked for the output */
static volatile uint16_t Last = NOBODY;        /* the last connection made */

/* Held: Whether the FPGA holds the line low, the USB port's DTR raised. */
static bool Held(void)
{
  int us;
  for (us = 0; us < HELD_US; us += 10) {
     if (gpio_get_level(UART_RX_GPIO))
        return false;
     esp_rom_delay_us(10);
  }
  return true;
}

/* Listen: The connection the console's output goes to, or NOBODY: what the last page wrote
** goes out first, or the FPGA would miss the end of its line. */
static void Listen(uint16_t connection)
{
  if (connection == NOBODY)
     uart_wait_tx_done(UART,pdMS_TO_TICKS(LAST_MS));
  Listening = connection;
  gpio_set_level(LINKED_GPIO,connection != NOBODY);
}

/* Written: A page's bytes, to the FPGA. With the driver's buffer full this waits, and the
** radio holds the page back. */
static int Written(uint16_t connection, uint16_t handle, struct ble_gatt_access_ctxt *access,
                   void *argument)
{
  uint8_t bytes[CHUNK];
  uint16_t length;
  (void)handle;
  (void)argument;
  if (access->op != BLE_GATT_ACCESS_OP_WRITE_CHR)
     return BLE_ATT_ERR_UNLIKELY;
  if (ble_hs_mbuf_to_flat(access->om,bytes,sizeof bytes,&length) != 0)
     return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
  if (connection == Listening)
     uart_write_bytes(UART,bytes,length);
  return 0;
}

static const struct ble_gatt_svc_def Services[] = {
  {
     .type = BLE_GATT_SVC_TYPE_PRIMARY,
     .uuid = &Service.u,
     .characteristics = (struct ble_gatt_chr_def[]) {
        {
           .uuid = &Rx.u,
           .access_cb = Written,
           .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_NO_RSP,
        },
        {
           .uuid = &Tx.u,
           .access_cb = Written,
           .val_handle = &TxHandle,
           .flags = BLE_GATT_CHR_F_NOTIFY,
        },
        { 0 }
     },
  },
  { 0 }
};

static int Event(struct ble_gap_event *event, void *argument);

/* Advertise: The service, which a page asks for, and the name in the scan's answer. */
static void Advertise(void)
{
  struct ble_hs_adv_fields fields = {0}, answer = {0};
  struct ble_gap_adv_params how = {0};
  fields.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
  fields.uuids128 = &Service;
  fields.num_uuids128 = 1;
  fields.uuids128_is_complete = 1;
  answer.name = (const uint8_t *)NAME;
  answer.name_len = strlen(NAME);
  answer.name_is_complete = 1;
  how.conn_mode = BLE_GAP_CONN_MODE_UND;
  how.disc_mode = BLE_GAP_DISC_MODE_GEN;
  how.itvl_min = how.itvl_max = BLE_GAP_ADV_ITVL_MS(30);
  if (ble_gap_adv_set_fields(&fields) == 0 && ble_gap_adv_rsp_set_fields(&answer) == 0)
     ble_gap_adv_start(Address,NULL,BLE_HS_FOREVER,&how,Event,NULL);
}

static int Event(struct ble_gap_event *event, void *argument)
{
  /* 15 ms, the shortest interval Apple accepts, and lost after 2 s, as the Pico W's. */
  static const struct ble_gap_upd_params Fast = {
     .itvl_min = 12, .itvl_max = 12, .latency = 0, .supervision_timeout = 200,
  };
  (void)argument;
  switch (event->type) {
     case BLE_GAP_EVENT_CONNECT:
        if (event->connect.status == 0) {
           Last = event->connect.conn_handle;
           ble_gap_update_params(event->connect.conn_handle,&Fast);
        }
        else
           Advertise();
        break;
     case BLE_GAP_EVENT_DISCONNECT:
        Listen(NOBODY);
        Advertise();
        break;
     case BLE_GAP_EVENT_SUBSCRIBE:
        if (event->subscribe.attr_handle == TxHandle)
           Listen(event->subscribe.cur_notify ? event->subscribe.conn_handle : NOBODY);
        break;
     default:
        break;
  }
  return 0;
}

/* StayVisible: Advertises again if nothing does. Advertise can fail: NimBLE tells of a
** connection lost as it began before it frees it, the only one there is room for, and
** tells nothing after. The wait leaves time to a connection that begins. */
static void StayVisible(void)
{
  static TickType_t seen;
  TickType_t now = xTaskGetTickCount();
  if (!ble_hs_synced() || ble_gap_adv_active() || ble_gap_conn_find(Last,NULL) == 0)
     seen = now;
  else if (now - seen >= pdMS_TO_TICKS(UNSEEN_MS)) {
     seen = now;
     Advertise();
  }
}

/* Output: The console's bytes, to the page, but for those from before it listened. A
** notification refused for want of buffers is sent again: the driver keeps what comes
** meanwhile. */
static void Output(void *argument)
{
  uint8_t bytes[CHUNK];
  uint16_t to = NOBODY;
  (void)argument;
  for (;;) {
     int room, length;
     struct os_mbuf *packet;
     StayVisible();
     if (to != Listening) {
        to = Listening;
        uart_flush_input(UART);
     }
     room = to == NOBODY ? 0 : ble_att_mtu(to) - 3;
     if (room <= 0 || room > CHUNK)
        room = CHUNK;
     length = uart_read_bytes(UART,bytes,room,pdMS_TO_TICKS(WAIT_MS));
     if (to != NOBODY && Held()) {   /* asked again until it is gone */
        ble_gap_terminate(to,BLE_ERR_REM_USER_CONN_TERM);
        continue;
     }
     while (length > 0 && to != NOBODY && to == Listening && !Held()) {
        packet = ble_hs_mbuf_from_flat(bytes,length);
        if (packet != NULL && ble_gatts_notify_custom(to,TxHandle,packet) == 0)
           break;
        vTaskDelay(pdMS_TO_TICKS(2));
     }
  }
}

static void Synchronised(void)
{
  if (ble_hs_util_ensure_addr(0) == 0 && ble_hs_id_infer_auto(0,&Address) == 0)
     Advertise();
}

static void Reset(int reason)
{
  (void)reason;
  Listen(NOBODY);
}

static void Host(void *argument)
{
  (void)argument;
  nimble_port_run();
  nimble_port_freertos_deinit();
}

void app_main(void)
{
  static const uart_config_t Line = {
     .baud_rate = BAUD, .data_bits = UART_DATA_8_BITS, .parity = UART_PARITY_DISABLE,
     .stop_bits = UART_STOP_BITS_1, .flow_ctrl = UART_HW_FLOWCTRL_DISABLE,
     .source_clk = UART_SCLK_DEFAULT,
  };
  esp_err_t stored;

  gpio_reset_pin(LINKED_GPIO);
  gpio_set_level(LINKED_GPIO,0);
  gpio_set_direction(LINKED_GPIO,GPIO_MODE_OUTPUT);
  ESP_ERROR_CHECK(uart_driver_install(UART,FROM_FPGA,TO_FPGA,0,NULL,0));
  ESP_ERROR_CHECK(uart_param_config(UART,&Line));
  ESP_ERROR_CHECK(uart_set_pin(UART,UART_TX_GPIO,UART_RX_GPIO,UART_PIN_NO_CHANGE,
                               UART_PIN_NO_CHANGE));

  stored = nvs_flash_init();   /* the radio's calibration */
  if (stored == ESP_ERR_NVS_NO_FREE_PAGES || stored == ESP_ERR_NVS_NEW_VERSION_FOUND) {
     ESP_ERROR_CHECK(nvs_flash_erase());
     stored = nvs_flash_init();
  }
  ESP_ERROR_CHECK(stored);

  ESP_ERROR_CHECK(nimble_port_init());
  ble_hs_cfg.sync_cb = Synchronised;
  ble_hs_cfg.reset_cb = Reset;
  ble_svc_gap_init();
  ble_svc_gatt_init();
  ESP_ERROR_CHECK(ble_svc_gap_device_name_set(NAME));
  ESP_ERROR_CHECK(ble_gatts_count_cfg(Services));
  ESP_ERROR_CHECK(ble_gatts_add_svcs(Services));
  xTaskCreate(Output,"output",4096,NULL,5,NULL);
  nimble_port_freertos_init(Host);
}

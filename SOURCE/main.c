/**
 * main.c — STM32F401CCU6 LED blink (bare register, no HAL)
 *
 * Onboard LED: PC13 (active-low on WeAct/BlackPill boards)
 *
 * Peripheral base addresses (RM0368):
 *   RCC   0x40023800
 *   GPIOC 0x40020800
 *
 * After reset the CPU runs on the 16 MHz HSI.
 * The delay loop is calibrated for 16 MHz — adjust DELAY_TICKS if
 * you later configure the PLL.
 */

/* ---- Register map (only what we need) ---- */
#define RCC_BASE    0x40023800UL
#define GPIOC_BASE  0x40020800UL

/* RCC AHB1 peripheral clock enable (RM0368 §6.3.9) */
#define RCC_AHB1ENR   (*(volatile unsigned long *)(RCC_BASE  + 0x30UL))

/* GPIOC registers (RM0368 §8.4) */
#define GPIOC_MODER   (*(volatile unsigned long *)(GPIOC_BASE + 0x00UL))
#define GPIOC_OTYPER  (*(volatile unsigned long *)(GPIOC_BASE + 0x04UL))
#define GPIOC_OSPEEDR (*(volatile unsigned long *)(GPIOC_BASE + 0x08UL))
#define GPIOC_PUPDR   (*(volatile unsigned long *)(GPIOC_BASE + 0x0CUL))
#define GPIOC_BSRR    (*(volatile unsigned long *)(GPIOC_BASE + 0x18UL))

/* Bit positions */
#define RCC_AHB1ENR_GPIOCEN   (1UL << 2)   /* GPIOC clock enable */
#define PIN13                 13U
#define MODER_OUTPUT          0x1UL         /* 01 = general-purpose output */

/* ~500 ms at 16 MHz HSI (3 cycles per loop iteration) */
#define DELAY_TICKS  2666666UL

/**
 * SystemInit — called by startup before .data/.bss init.
 * Weak so ST's system_stm32f4xx.c overrides it when added to SOURCE/.
 * Enables FPU CPACR — required for hard-float ABI (-mfloat-abi=hard).
 */
__attribute__((weak)) void SystemInit(void)
{
    /* CPACR at 0xE000ED88: CP10+CP11 full access (bits 20-23) */
    *((volatile unsigned long *)0xE000ED88UL) |= (0xFUL << 20);
    __asm volatile ("dsb");
    __asm volatile ("isb");
}

static void delay(volatile unsigned long ticks)
{
    while (ticks--) {}
}

int main(void)
{
    /* 1. Enable GPIOC clock */
    RCC_AHB1ENR |= RCC_AHB1ENR_GPIOCEN;
    (void)RCC_AHB1ENR; /* dummy read — ensures clock is on before we touch GPIO */

    /* 2. Configure PC13 as output
     *    MODER bits [27:26] = 01 (output); clear first, then set */
    GPIOC_MODER &= ~(0x3UL << (PIN13 * 2));
    GPIOC_MODER |=  (MODER_OUTPUT << (PIN13 * 2));

    /* Push-pull (OTYPER bit 13 = 0, default) */
    GPIOC_OTYPER &= ~(1UL << PIN13);

    /* Low speed (OSPEEDR bits [27:26] = 00, default) */
    GPIOC_OSPEEDR &= ~(0x3UL << (PIN13 * 2));

    /* No pull-up/pull-down (PUPDR bits [27:26] = 00, default) */
    GPIOC_PUPDR &= ~(0x3UL << (PIN13 * 2));

    /* 3. Blink — PC13 is active-low on WeAct BlackPill boards */
    while (1)
    {
        GPIOC_BSRR = (1UL << PIN13);           /* set   PC13 → LED off  */
        delay(DELAY_TICKS);
        GPIOC_BSRR = (1UL << (PIN13 + 16));    /* reset PC13 → LED on   */
        delay(DELAY_TICKS);
    }
}

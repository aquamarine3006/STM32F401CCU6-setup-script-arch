/**
 * main.c — STM32F401CCU6 LED blink, bare-metal (no HAL)
 *
 * Target board : WeAct / BlackPill STM32F401CCU6
 * LED          : PC13, active-low (LED on when pin is driven LOW)
 * Clock        : 16 MHz HSI (reset default — no PLL configured)
 *
 * Register references: RM0368 (STM32F401 reference manual)
 *   RCC base  0x40023800  §6
 *   GPIO base 0x40020800  §8
 */

#define RCC_BASE    0x40023800UL
#define GPIOC_BASE  0x40020800UL

#define RCC_AHB1ENR          (*(volatile unsigned long *)(RCC_BASE  + 0x30UL))
#define RCC_AHB1ENR_GPIOCEN  (1UL << 2)

#define GPIOC_MODER     (*(volatile unsigned long *)(GPIOC_BASE + 0x00UL))
#define GPIOC_OTYPER    (*(volatile unsigned long *)(GPIOC_BASE + 0x04UL))
#define GPIOC_OSPEEDR   (*(volatile unsigned long *)(GPIOC_BASE + 0x08UL))
#define GPIOC_PUPDR     (*(volatile unsigned long *)(GPIOC_BASE + 0x0CUL))
#define GPIOC_BSRR      (*(volatile unsigned long *)(GPIOC_BASE + 0x18UL))

#define PIN13           13U
#define MODER_OUTPUT    0x1UL

/* Calibrated for 16 MHz HSI: ~3 cycles/iteration → ~500 ms per call.
   Adjust if you configure the PLL to a higher speed. */
#define DELAY_TICKS     2666666UL

/**
 * SystemInit — called by startup before .data/.bss are initialised.
 *
 * Marked weak so ST's system_stm32f4xx.c overrides it if present.
 * Enables the FPU (CP10+CP11) — required for -mfloat-abi=hard.
 */
__attribute__((weak)) void SystemInit(void)
{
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
    /* Enable GPIOC clock. Dummy read ensures clock is up before first access. */
    RCC_AHB1ENR |= RCC_AHB1ENR_GPIOCEN;
    (void)RCC_AHB1ENR;

    /* Configure PC13 as push-pull output, low speed, no pull. */
    GPIOC_MODER  &= ~(0x3UL  << (PIN13 * 2));
    GPIOC_MODER  |=  (MODER_OUTPUT << (PIN13 * 2));
    GPIOC_OTYPER  &= ~(1UL   << PIN13);
    GPIOC_OSPEEDR &= ~(0x3UL << (PIN13 * 2));
    GPIOC_PUPDR   &= ~(0x3UL << (PIN13 * 2));

    /* Blink. BSRR is atomic: upper 16 bits reset, lower 16 bits set.
       PC13 is active-low: HIGH = LED off, LOW = LED on. */
    while (1)
    {
        GPIOC_BSRR = (1UL << PIN13);           /* HIGH → LED off */
        delay(DELAY_TICKS);
        GPIOC_BSRR = (1UL << (PIN13 + 16));    /* LOW  → LED on  */
        delay(DELAY_TICKS);
    }
}

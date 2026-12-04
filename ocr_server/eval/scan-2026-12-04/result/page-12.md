12. Interrupt Service Routine (ISR):

The external interrupts are received by the INTO & INTI and these interrupts will be sent to the processor. The main role of the ISR is to receive the interrupts and send it to the processor.

13.
<mermaid>
graph TD
    A[Sensor<br>(Checks for darkness)] --> B[Processor<br>(Checks the info given)]
    B --> C[Actuator<br>(Processor told to turn on light)]
    C --> D[Turns ON light.]
</mermaid>

14.
<mermaid>
graph TD
    A[DTH 11/DTH 22 sensor] --> B[processor]
    B --> C{Low moisture?}
    C -- Yes --> D[Turn ON water pump]
    C -- No --> E[Nothing]
    B --> F{High moisture?}
    F -- Yes --> G[Turn on fan]
    F -- No --> H[Nothing]
</mermaid>

Page No. 12
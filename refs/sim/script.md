# How SIM cards prove you hold a key without revealing it

**Format:** annotated talking head  
**Runtime:** ~90s  
**Style:** easy for anyone, technically accurate, explained in plain language


How would you prove you hold a key… without revealing it?

I've been working with cellular tech recently and ran into the problem of why the network credentials can't just be stored with your data but a separate SIM card or eSIM chip is always needed

Here's why. Inside the SIM is a secret key called Ki. Your carrier holds the only other copy. The chip is built so Ki can never leave it — it's never sent over the air, and even your phone's own processor can't read it. 

So how does the network know it’s really you? 
It sends a challenge in the form of a random number. 
Your SIM mixes this number with Ki using a keyed one-way function burned into the chip, and produces a response. The phone sends only that response back.

Meanwhile, the network does the exact same math with its copy of Ki. If the answers match — you get connected.

Pretty cool but the wild thing about this is that it was designed in the eighties and it works just as well today. The forward step of getting the result is cheap on purpose, but going the other way is practically impossible. 

Meaning if someone were to snoop the network traffic for both the challenge and result, Ki can't be figured out from those directly. 

They would have to run the forward algorithm again and again with different guesses until they get the right result. The search space is so vast that even with the world's fastest supercomputer it would take trillions of years. I'll include the back-of-the-envelope calculation in the comments in case you're interested.

This idea — proving you know a secret without saying it — is everywhere in authentication. Because a leaked secret is a disaster, but a leaked answer is worthless. Every response works exactly once. The secret never moves.

In the comments:
Hopefully now you can sleep peacefully knowing the purpose and operation of SIMs. Here's the math I referred to:

The world's fastest supercomputer right now is LineShine in Shenzhen, China, which does about 2 quintillion operations per second. Let's be absurdly generous and say every single operation is a full key guess. Ki is 128 bits so there are 2¹²⁸ = 3.4×10³⁸ keys.

3.4×10³⁸ keys ÷ 2×10¹⁸ guesses/sec
≈ 1.7×10²⁰ seconds
≈ 5 trillion years

